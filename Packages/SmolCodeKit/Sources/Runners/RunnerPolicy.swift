import AppCore
import Foundation

/// Idle timeout and concurrency limit (ADR 0011, docs/architecture/process-lifecycle.md). Pure: callers
/// pass snapshots and the current time, so tests use any instant they like.
///
/// A Session that is running a turn or awaiting approval is never chosen.
public struct RunnerPolicy: Sendable, Equatable {
    /// Stop a Runner idle for this long. Resuming is cheap (`--resume`).
    public var idleTimeout: Duration
    /// At most this many Sessions with a live process.
    public var maxRunning: Int

    public init(idleTimeout: Duration = .seconds(5 * 60), maxRunning: Int = 4) {
        self.idleTimeout = idleTimeout
        self.maxRunning = max(1, maxRunning)
    }

    /// What the policy needs to know about one Runner.
    public struct Snapshot: Sendable, Equatable {
        public var session: SessionID
        public var state: RunnerState
        public var lastActivity: ContinuousClock.Instant
        /// Kept alive while idle (Remote Control is on, ADR 0064, or commands run on, ADR 0225): never timed out or evicted.
        public var pinned: Bool

        public init(session: SessionID, state: RunnerState, lastActivity: ContinuousClock.Instant, pinned: Bool = false) {
            self.session = session
            self.state = state
            self.lastActivity = lastActivity
            self.pinned = pinned
        }

        var hasProcess: Bool { if case .exited = state { false } else { true } }
    }

    public enum Admission: Sendable, Equatable {
        case admit
        /// Stop these idle Sessions (least recently used first), then start.
        case evict([SessionID])
        /// Every running Session is busy: ask the user. Nothing busy is stopped silently.
        case atCapacity(busy: [SessionID])
    }

    /// Idle Runners whose last activity is at least `idleTimeout` ago.
    public func idleTimedOut(_ runners: [Snapshot], now: ContinuousClock.Instant) -> [SessionID] {
        runners.filter { $0.state == .idle && !$0.pinned && now - $0.lastActivity >= idleTimeout }.map(\.session)
    }

    /// Whether `session` may start, given the other Runners.
    public func admit(_ session: SessionID, among runners: [Snapshot]) -> Admission {
        let others = runners.filter { $0.session != session && $0.hasProcess }
        let excess = others.count - (maxRunning - 1)
        guard excess > 0 else { return .admit }
        let idle = others.filter { $0.state == .idle && !$0.pinned }.sorted { $0.lastActivity < $1.lastActivity }
        guard idle.count >= excess else {
            return .atCapacity(busy: others.filter { $0.state != .idle || $0.pinned }.map(\.session))
        }
        return .evict(idle.prefix(excess).map(\.session))
    }
}

public enum RunnerPoolError: Error, Sendable, Equatable, CustomStringConvertible {
    /// All `maxRunning` Sessions are busy.
    case atCapacity(busy: [SessionID])
    /// The app is quitting.
    case closing

    public var description: String {
        switch self {
        case .closing: "the app is quitting."
        case .atCapacity(let busy): "\(busy.count) Sessions are busy, the most that run at once. Stop one’s turn, or the commands it left running."
        }
    }
}

/// Holds the app's Runners and applies `RunnerPolicy`: evicts the LRU idle Runner when starting one more,
/// and stops idle Runners on `sweep()`. The clock is injected.
@MainActor
public final class RunnerPool {
    public var policy: RunnerPolicy
    public private(set) var runners: [SessionID: any SessionRunner] = [:]
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(policy: RunnerPolicy = RunnerPolicy(),
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.policy = policy
        self.now = now
    }

    public func runner(for session: SessionID) -> (any SessionRunner)? { runners[session] }

    /// The app is quitting: nothing starts any more, and a turn cut off now must not start anything (a nested Session's end wakes its parent, ADR 0205).
    public private(set) var isClosing = false

    /// Whether `session` could start now, stopping only idle ones.
    public func hasRoom(for session: SessionID) -> Bool {
        if case .atCapacity = policy.admit(session, among: snapshots()) { false } else { true }
    }

    /// Starts `runner` for `launch`, first stopping LRU idle Runners if the limit is reached. Throws
    /// `RunnerPoolError.atCapacity` if every running Session is busy, unless `exceedingLimit`, and `.closing` once the app quits. `spawn`: starts it in the Runner's own way,
    /// for what only this launch takes (the terminal's first prompt).
    public func start(_ runner: any SessionRunner, _ launch: SessionLaunch, cwd: URL,
                      exceedingLimit: Bool = false, spawn: (() async throws -> Void)? = nil) async throws {
        guard !isClosing else { throw RunnerPoolError.closing }
        let session = launch.sessionID
        starting.insert(session)
        defer { starting.remove(session) }
        // One at a time, looking again after each: stopping takes seconds, and one that was idle may have got a prompt meanwhile.
        var stopped: Set<SessionID> = []
        making: while true {
            switch policy.admit(session, among: snapshots()) {
            case .admit: break making
            case .evict(let victims):
                guard let victim = victims.first(where: { !stopped.contains($0) }) else { break making }
                stopped.insert(victim)
                await runners[victim]?.shutdown()
            case .atCapacity(let busy):
                if !exceedingLimit { throw RunnerPoolError.atCapacity(busy: busy) }
                break making
            }
        }
        guard !isClosing else { throw RunnerPoolError.closing }  // it may have waited for the idle ones to stop
        runners[session] = runner
        if let spawn { try await spawn() } else { try await runner.start(launch, cwd: cwd) }
        if isClosing {
            await runner.shutdown()
            throw RunnerPoolError.closing
        }
        if sweeping == nil { sweeping = Task { await runSweeps() } }
    }

    /// Stops Runners idle for `policy.idleTimeout`. Returns the stopped Sessions.
    @discardableResult
    public func sweep() async -> [SessionID] {
        var stopped: [SessionID] = []
        for session in policy.idleTimedOut(snapshots(), now: now()) {
            // Stopping the ones before took seconds: it may have got a prompt meanwhile.
            guard policy.idleTimedOut(snapshots(), now: now()).contains(session) else { continue }
            await runners[session]?.shutdown()
            stopped.append(session)
        }
        return stopped
    }

    /// The sweeps run while a Runner has a process (only those time out), so nothing wakes the app otherwise.
    private var sweeping: Task<Void, Never>?

    /// Calls `sweep()` every `interval` while a Runner has a process, or until the task is cancelled.
    public func runSweeps(every interval: Duration = .seconds(30)) async {
        while !Task.isCancelled, snapshots().contains(where: \.hasProcess) {
            try? await Task.sleep(for: interval)
            await sweep()
        }
        sweeping = nil
    }

    /// Forgets the Runner of a process that was stopped. Not when the Session has started again since: that one still has to be stopped one day.
    public func remove(_ session: SessionID) {
        if starting.contains(session) { return }
        if let runner = runners[session] { guard case .exited = runner.currentState else { return } }
        runners[session] = nil
        pinned.remove(session)
    }

    private var starting: Set<SessionID> = []

    /// Sessions kept alive while idle (Remote Control on, ADR 0064).
    public var pinned: Set<SessionID> = []

    /// Shuts every Runner down at once (each one's grace period runs in parallel, so quitting takes about
    /// one grace period, not one per Session). One that's still starting has nothing to stop yet: it's stopped as soon as its process is there.
    /// Its caller sets the limit: cancelled, it no longer waits for those.
    public func shutdownAll() async {
        isClosing = true
        // Runners are main-actor objects; their shutdowns suspend while waiting on the supervisor, so
        // main-actor tasks interleave and the grace periods overlap.
        let tasks = runners.values.map { runner in Task { @MainActor in await runner.shutdown() } }
        for task in tasks { await task.value }
        while !starting.isEmpty, !Task.isCancelled {
            for session in starting { if let runner = runners[session], !runner.isStopping { Task { await runner.shutdown() } } }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func snapshots() -> [RunnerPolicy.Snapshot] {
        runners.map { RunnerPolicy.Snapshot(session: $0.key, state: $0.value.currentState,
                                            lastActivity: $0.value.lastActivity, pinned: pinned.contains($0.key) || $0.value.hasRunningCommands) }
    }
}
