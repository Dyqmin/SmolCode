import AppCore
import Runners

/// Where each Session's process is, whichever Strategy runs it, and what may follow (ADRs 0233, 0234). A Session has one process at a time, so both
/// Strategies start here. Only the starts and rewinds are kept; whether a process runs or is stopping is its Runner's to say, as it can end by itself and
/// the pool stops idle ones.
@MainActor
final class SessionLifecycle {
    enum Strategy: CaseIterable { case headless, terminal }

    enum Phase: Equatable {
        case stopped
        /// On its way: from the draft's checkout until everything that must come before a prompt is done. The process may run already.
        case starting(Strategy)
        case running(Strategy)
        case stopping(Strategy)
        /// Between its processes: the old one is stopped, and the files are restored, by a second process on the Session.
        case rewinding
    }

    /// Why a Session can't start with one Strategy, or be rewound: something else has it.
    enum Refusal: Error, Equatable, CustomStringConvertible {
        case starting(Strategy)
        case runsInTerminal
        case rewinding
        /// The start waited for a rewind, which failed: what it was for isn't there.
        case rewindFailed(String)

        var description: String {
            switch self {
            case .starting(.headless): "the Session is starting. Try again in a moment."
            case .starting(.terminal): "the Session’s terminal is starting. Try again in a moment."
            case .runsInTerminal: "the Session runs in the terminal. Switch back from it first."
            case .rewinding: "the Session is being rewound."
            case .rewindFailed(let reason): "the rewind it waited for failed: \(reason)"
            }
        }
    }

    private var starts: [SessionID: (strategy: Strategy, task: Task<Void, any Error>)] = [:]
    private var rewinds: [SessionID: Task<Void, any Error>] = [:]
    /// The Session's Runner for a Strategy, if it has one.
    private let runner: (SessionID, Strategy) -> (any SessionRunner)?

    init(runner: @escaping (SessionID, Strategy) -> (any SessionRunner)?) { self.runner = runner }

    func phase(of id: SessionID) -> Phase {
        if let start = starts[id] { return .starting(start.strategy) }
        if rewinds[id] != nil { return .rewinding }
        var phase = Phase.stopped
        for strategy in Strategy.allCases {
            guard let runner = runner(id, strategy) else { continue }
            if runner.isStopping { return .stopping(strategy) }
            if case .exited = runner.currentState { continue }
            phase = .running(strategy)
        }
        return phase
    }

    /// Runs `work`, which starts the Session's process, as its one start. Until it returns the Session is `starting`.
    /// - One with the same Strategy is under way: waits for that one instead, or with `joining` false is refused.
    /// - One with the other is: refused. Neither cuts the other off.
    /// - A process is stopping: starts once it's gone.
    /// - It's being rewound: starts once that's over, or fails with it.
    /// - The terminal runs: headless is refused; the user switches back first. A headless process is `work`'s to stop, between turns only.
    func start(_ strategy: Strategy, _ id: SessionID, joining: Bool = true, _ work: @escaping @MainActor () async throws -> Void) async throws {
        while true {
            switch phase(of: id) {
            case .starting(strategy) where joining: return try await starts[id]!.task.value
            case .starting(let other): throw Refusal.starting(other)
            case .running(.terminal) where strategy == .headless: throw Refusal.runsInTerminal
            case .stopping(let stopping): await runner(id, stopping)?.shutdown()  // returns when that's over
            case .rewinding:
                do { try await rewinds[id]!.value } catch { throw Refusal.rewindFailed((error as? HarnessRefusal)?.reason ?? "\(error)") }
            case .stopped, .running:
                let start = Task {
                    defer { starts[id] = nil }
                    try await work()
                }
                starts[id] = (strategy, start)
                return try await start.value
            }
        }
    }

    /// Runs `work`, which stops the idle process and rewinds, while nothing can start in the Session. Refused while a start or another rewind is
    /// under way, or the terminal has the Session.
    func rewind(_ id: SessionID, _ work: @escaping @MainActor () async throws -> Void) async throws {
        if let refusal = refusesRewind(id) { throw refusal }
        let rewind = Task {
            defer { rewinds[id] = nil }
            try await work()
        }
        rewinds[id] = rewind
        try await rewind.value
    }

    /// Waits for the rewinds under way. Its caller sets the limit: cancelled, it stops waiting, and they go on.
    func rewindsEnded() async {
        while !rewinds.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func refusesRewind(_ id: SessionID) -> Refusal? {
        switch phase(of: id) {
        case .stopped, .running(.headless), .stopping(.headless): nil
        case .starting(let strategy): .starting(strategy)
        case .running(.terminal), .stopping(.terminal): .runsInTerminal
        case .rewinding: .rewinding
        }
    }

    /// Waits for the start under way, if there's one, whatever becomes of it.
    func startEnded(_ id: SessionID) async { _ = await starts[id]?.task.result }
}
