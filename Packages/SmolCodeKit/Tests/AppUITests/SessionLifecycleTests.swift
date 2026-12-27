import AppCore
import Foundation
import Testing
@testable import AppUI
import Runners

/// ADR 0233's table, by itself: the Runners are only a state here, and a start or a stop ends when the test says.
@MainActor
struct SessionLifecycleTests {
    typealias Strategy = SessionLifecycle.Strategy
    typealias Refusal = SessionLifecycle.Refusal
    struct Failure: Error {}

    final class Runner: SessionRunner {
        let capabilities: StrategyCapabilities = []
        let state = AsyncStream<RunnerState> { _ in }
        var currentState: RunnerState = .exited(status: nil)
        let lastActivity = ContinuousClock.now
        var sessionID: SessionID?
        private(set) var isStopping = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func start(_ launch: SessionLaunch, cwd: URL) async throws {}
        func send(_ prompt: String) async throws {}
        func interrupt() async throws {}
        func shutdown() async {
            isStopping = true
            await withCheckedContinuation { waiting.append($0) }
        }
        /// The process is gone, stopped or by itself.
        func exit() {
            (currentState, isStopping) = (.exited(status: 0), false)
            for waiter in waiting { waiter.resume() }
            waiting = []
        }
    }

    /// The work of the starts: each waits for `end`.
    @MainActor final class Work {
        private(set) var launches = 0
        private var ends: [CheckedContinuation<Void, any Error>] = []
        func run() async throws {
            launches += 1
            try await withCheckedThrowingContinuation { ends.append($0) }
        }
        func end(_ result: Result<Void, any Error> = .success(())) { ends.removeFirst().resume(with: result) }
    }

    let id = SessionID("s"), headless = Runner(), terminal = Runner(), work = Work()
    let lifecycle: SessionLifecycle

    init() { lifecycle = SessionLifecycle { [headless, terminal] _, strategy in strategy == .headless ? headless : terminal } }

    private func runner(_ strategy: Strategy) -> Runner { strategy == .headless ? headless : terminal }

    /// A start under way, or waiting.
    private func start(_ strategy: Strategy, joining: Bool = true) async -> Task<Void, any Error> {
        let task = Task { [work] in try await lifecycle.start(strategy, id, joining: joining) { try await work.run() } }
        await settle()
        return task
    }

    /// Whatever can go on has: nothing here waits for time.
    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    @Test(.timeLimit(.minutes(1)), arguments: Strategy.allCases) func twoStartsAreOne(_ strategy: Strategy) async throws {
        let first = await start(strategy), second = await start(strategy)
        #expect(work.launches == 1 && lifecycle.phase(of: id) == .starting(strategy) && lifecycle.phase(of: SessionID("other")) == .stopped)
        runner(strategy).currentState = .idle
        #expect(lifecycle.phase(of: id) == .starting(strategy))  // it runs, but what comes before a prompt isn't done
        work.end()
        try await first.value
        try await second.value
        #expect(work.launches == 1 && lifecycle.phase(of: id) == .running(strategy))
    }

    @Test(.timeLimit(.minutes(1))) func aCommandDoesntJoinTheTerminalsStart() async throws {
        let opening = await start(.terminal), command = await start(.terminal, joining: false)
        await #expect(throws: Refusal.starting(.terminal)) { try await command.value }
        work.end()
        try await opening.value
        #expect(work.launches == 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(Strategy.headless, Strategy.terminal), (.terminal, .headless)])
    func neitherCutsTheOthersStartOff(starting: Strategy, asked: Strategy) async throws {
        let first = await start(starting), second = await start(asked)
        await #expect(throws: Refusal.starting(starting)) { try await second.value }
        #expect(lifecycle.phase(of: id) == .starting(starting))
        work.end()
        try await first.value
        #expect(work.launches == 1)
    }

    @Test(.timeLimit(.minutes(1))) func onlyTheTerminalTakesOver() async throws {
        terminal.currentState = .running
        let refused = await start(.headless)
        await #expect(throws: Refusal.runsInTerminal) { try await refused.value }
        terminal.exit()
        headless.currentState = .idle
        let open = await start(.terminal)
        #expect(work.launches == 1 && !headless.isStopping)  // stopping it is the start's own work
        work.end()
        try await open.value
    }

    @Test(.timeLimit(.minutes(1)), arguments: Strategy.allCases, Strategy.allCases) func aStartWaitsForAStop(of stopping: Strategy, asked: Strategy) async throws {
        runner(stopping).currentState = .idle
        let stop = Task { await runner(stopping).shutdown() }
        await settle()
        #expect(lifecycle.phase(of: id) == .stopping(stopping))
        // Several wait: they become one start.
        let first = await start(asked), second = await start(asked)
        #expect(work.launches == 0)
        runner(stopping).exit()
        await settle()
        #expect(work.launches == 1 && lifecycle.phase(of: id) == .starting(asked))
        work.end()
        try await first.value
        try await second.value
        await stop.value
        #expect(work.launches == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aFailedStartFailsForEveryoneAndLetsGo() async throws {
        let first = await start(.headless), second = await start(.headless)
        work.end(.failure(Failure()))
        await #expect(throws: Failure.self) { try await first.value }
        await #expect(throws: Failure.self) { try await second.value }
        #expect(lifecycle.phase(of: id) == .stopped)
        let retry = await start(.terminal)
        #expect(work.launches == 2)
        work.end()
        try await retry.value
    }

    /// Nobody reports it: the phase is the Runner's own word.
    @Test(.timeLimit(.minutes(1)), arguments: Strategy.allCases) func aProcessThatEndsByItselfIsStopped(_ strategy: Strategy) async throws {
        runner(strategy).currentState = .running
        #expect(lifecycle.phase(of: id) == .running(strategy))
        runner(strategy).exit()
        #expect(lifecycle.phase(of: id) == .stopped)
        let again = await start(.headless)
        #expect(work.launches == 1)
        work.end()
        try await again.value
    }

    @Test(.timeLimit(.minutes(1))) func waitingForAStartToEndTakesItsFailureToo() async throws {
        await lifecycle.startEnded(id)  // none
        let first = await start(.terminal)
        var isOver = false
        let wait = Task { await lifecycle.startEnded(id); isOver = true }
        await settle()
        #expect(!isOver)
        work.end(.failure(Failure()))
        await wait.value
        _ = await first.result
        #expect(isOver)
    }

    // MARK: Rewinds (ADR 0233)

    private func rewind() async -> Task<Void, any Error> {
        let task = Task { [work] in try await lifecycle.rewind(id) { try await work.run() } }
        await settle()
        return task
    }

    @Test(.timeLimit(.minutes(1)), arguments: Strategy.allCases) func aStartWaitsForARewind(_ asked: Strategy) async throws {
        headless.currentState = .idle
        let rewind = await rewind()
        #expect(work.launches == 1 && lifecycle.phase(of: id) == .rewinding)
        headless.exit()
        #expect(lifecycle.phase(of: id) == .rewinding)
        let first = await start(asked), second = await start(asked)
        #expect(work.launches == 1)
        work.end()
        try await rewind.value
        await settle()
        #expect(work.launches == 2 && lifecycle.phase(of: id) == .starting(asked))
        work.end()
        try await first.value
        try await second.value
        #expect(work.launches == 2)
    }

    @Test(.timeLimit(.minutes(1)), arguments: Strategy.allCases) func aStartThatWaitedFailsWithTheRewind(_ asked: Strategy) async throws {
        let rewind = await rewind(), waiting = await start(asked)
        work.end(.failure(HarnessRefusal(reason: "No checkpoint.")))
        await #expect(throws: HarnessRefusal.self) { try await rewind.value }
        await #expect(throws: Refusal.rewindFailed("No checkpoint.")) { try await waiting.value }
        #expect(work.launches == 1 && lifecycle.phase(of: id) == .stopped)
        let retry = await start(asked)
        work.end()
        try await retry.value
    }

    /// Not while something else has the Session.
    @Test(.timeLimit(.minutes(1))) func aRewindIsRefusedMeanwhile() async throws {
        for strategy in Strategy.allCases {
            let start = await start(strategy), refused = await rewind()
            await #expect(throws: Refusal.starting(strategy)) { try await refused.value }
            work.end()
            try await start.value
        }
        let first = await rewind(), second = await rewind()
        await #expect(throws: Refusal.rewinding) { try await second.value }
        work.end()
        try await first.value
        terminal.currentState = .running
        let inTerminal = await rewind()
        await #expect(throws: Refusal.runsInTerminal) { try await inTerminal.value }
        #expect(work.launches == 3)
    }
}
