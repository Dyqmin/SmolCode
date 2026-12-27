import AppCore
import Runners

/// Where each Session's process is, whichever Strategy runs it, and what may follow (ADR 0233). A Session has one process at a time, so both
/// Strategies start here. Only the starts are kept; whether a process runs or is stopping is its Runner's to say, as it can end by itself and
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
    }

    /// Why a Session can't start with one Strategy: the other has it.
    enum Refusal: Error, Equatable, CustomStringConvertible {
        case starting(Strategy)
        case runsInTerminal

        var description: String {
            switch self {
            case .starting(.headless): "the Session is starting. Try again in a moment."
            case .starting(.terminal): "the Session’s terminal is starting. Try again in a moment."
            case .runsInTerminal: "the Session runs in the terminal. Switch back from it first."
            }
        }
    }

    private var starts: [SessionID: (strategy: Strategy, task: Task<Void, any Error>)] = [:]
    /// The Session's Runner for a Strategy, if it has one.
    private let runner: (SessionID, Strategy) -> (any SessionRunner)?

    init(runner: @escaping (SessionID, Strategy) -> (any SessionRunner)?) { self.runner = runner }

    func phase(of id: SessionID) -> Phase {
        if let start = starts[id] { return .starting(start.strategy) }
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
    /// - The terminal runs: headless is refused; the user switches back first. A headless process is `work`'s to stop, between turns only.
    func start(_ strategy: Strategy, _ id: SessionID, joining: Bool = true, _ work: @escaping @MainActor () async throws -> Void) async throws {
        while true {
            switch phase(of: id) {
            case .starting(strategy) where joining: return try await starts[id]!.task.value
            case .starting(let other): throw Refusal.starting(other)
            case .running(.terminal) where strategy == .headless: throw Refusal.runsInTerminal
            case .stopping(let stopping): await runner(id, stopping)?.shutdown()  // returns when that's over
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

    /// Waits for the start under way, if there's one, whatever becomes of it.
    func startEnded(_ id: SessionID) async { _ = await starts[id]?.task.result }
}
