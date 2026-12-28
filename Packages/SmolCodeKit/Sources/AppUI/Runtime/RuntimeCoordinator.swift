import AppCore
import Foundation
import Observation
import Runners
import SessionIndex

/// The Sessions' headless processes: the one way to start any harness's (ADRs 0222, 0232), and to stop one that's idle. A start is one
/// sequence, in order, and there's one at a time per Session: whoever asks meanwhile gets the same one (`SessionLifecycle`).
@MainActor @Observable
final class RuntimeCoordinator {
    /// What the start needs of the app, in the order it's used.
    struct Needs {
        /// Once the shell's `PATH` is read (ADR 0171). Nil: the app is gone.
        var services: @MainActor () async -> RunnerServices?
        /// Ends the draft: its folder and Section are settled.
        var commitDraft: @MainActor (SessionID) -> Void
        var folder: @MainActor (SessionID) -> URL?
        /// Listens to what the Session's turns, goal and commands do.
        var follow: @MainActor (SessionRuntime) -> Void
        /// The process took the rewind that waited for it.
        var rewindTaken: @MainActor (SessionID) -> Void
        var transcriptMoved: @MainActor (URL, SessionID) async -> Void
        /// It runs, and everything above is done: what lasts only as long as a process is turned on again.
        var started: @MainActor (SessionRuntime) async -> Void
        /// An idle process was stopped, to start again later.
        var stoppedIdle: @MainActor (SessionID) -> Void
        /// Shows an error.
        var show: @MainActor (String) -> Void
    }

    /// By Session: those with a process, that had one, or whose first one is about to start.
    private(set) var runtimes: [SessionID: SessionRuntime] = [:]

    @ObservationIgnored private let lifecycle: SessionLifecycle
    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let accounts: AccountStore
    @ObservationIgnored private let draftCheckout: DraftCheckoutCoordinator
    @ObservationIgnored private let needs: Needs

    init(lifecycle: SessionLifecycle, store: SessionIndexStore, harnesses: HarnessRegistry, accounts: AccountStore, draftCheckout: DraftCheckoutCoordinator, needs: Needs) {
        self.lifecycle = lifecycle
        self.store = store
        self.harnesses = harnesses
        self.accounts = accounts
        self.draftCheckout = draftCheckout
        self.needs = needs
    }

    subscript(_ id: SessionID) -> SessionRuntime? { runtimes[id] }

    /// Its process, headless or the terminal's, is on its way: it may run already, but isn't ready for a prompt. Not observable.
    func isStarting(_ id: SessionID) -> Bool { if case .starting = lifecycle.phase(of: id) { true } else { false } }

    // MARK: Starting

    /// The Session's running process, started if needed. When it returns, a prompt can go out: the index knows the harness's thread, and
    /// the transcript is the file it writes to. A start that failed can be tried again. Throws a `SessionLifecycle.Refusal` while the terminal has the Session.
    func start(_ id: SessionID) async throws -> SessionRuntime {
        if !accounts.outdatedProcesses.contains(id), lifecycle.phase(of: id) == .running(.headless), let running = running(id) { return running }
        try await lifecycle.start(.headless, id) { [self] in try await launch(id) }
        guard let runtime = runtimes[id] else { throw CancellationError() }
        return runtime
    }

    /// Not one that's stopping: it takes nothing more.
    private func running(_ id: SessionID) -> SessionRuntime? {
        runtimes[id].flatMap { $0.runner.isProcessRunning && !$0.runner.isStopping ? $0 : nil }
    }

    func add(_ runtime: SessionRuntime) { runtimes[runtime.sessionID] = runtime }

    private func launch(_ id: SessionID) async throws {
        if accounts.outdatedProcesses.contains(id), await stopNow(id) { accounts.outdatedProcessEnded(id) }
        if running(id) != nil { return }
        accounts.outdatedProcessEnded(id)
        guard let services = await needs.services() else { throw CancellationError() }
        defer { draftCheckout.startEnded(id) }
        var driver: any HarnessDriver
        repeat {
            driver = harnesses.driver(of: id)
            // Both throw before anything of the draft is settled.
            do { try driver.checkInstalled(services) } catch {
                // Not on the `PATH` an earlier launch saved: it may have moved since.
                guard await services.replaceRememberedPATH() else { throw error }
                try driver.checkInstalled(services)
            }
            try await draftCheckout.checkOut(id, in: needs.folder(id))
        } while harnesses.driver(of: id) !== driver  // another agent was picked while git worked
        needs.commitDraft(id)
        guard let cwd = needs.folder(id) else { throw LaunchError.unknownCwd }
        let start = try driver.prepareStart(of: id, services: services)
        let runtime = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: cwd, runner: start.runner)
        needs.follow(runtime)
        driver.connect(runtime, of: id)
        add(runtime)
        try await services.pool.start(start.runner, start.launch, cwd: cwd)
        needs.rewindTaken(id)  // before another file shows: what it hides is a place in the old one
        let started = await driver.started(runtime, of: id)
        // Before its file appears, so the index files it under this Session.
        if let thread = started.thread {
            do { try store.noteThread(thread, of: id, harness: harnesses.harness(of: id)) } catch {
                await undoLaunch(of: runtime, services)
                throw error
            }
        }
        driver.remember(started, of: id)
        if let file = started.file { await needs.transcriptMoved(file, id) }
        await needs.started(runtime)
    }

    /// The process runs, but the start failed: it's stopped, or the next one to ask would get it unfinished. Its Runner goes too: that knows a
    /// thread nothing was said in, which can't be resumed (codex-facts).
    private func undoLaunch(of runtime: SessionRuntime, _ services: RunnerServices) async {
        await runtime.runner.shutdown()
        services.pool.remove(runtime.sessionID)
        runtimes[runtime.sessionID] = nil
    }

    // MARK: Stopping

    /// Something a process only reads at its start has changed: the next message starts it again with that. Never stops work: not a turn, a
    /// goal (`running` from its first turn to its last), or commands that outlived their turn (ADR 0225). False: it goes on as it was.
    @discardableResult
    func stopIfIdle(_ id: SessionID) async -> Bool {
        // One that's starting may have read the old already, and has a prompt coming.
        guard !isStarting(id) else { return false }
        return await stopNow(id)
    }

    private func stopNow(_ id: SessionID) async -> Bool {
        guard let runtime = running(id) else { return true }
        guard runtime.runner.currentState == .idle, !runtime.runner.hasRunningCommands else { return false }
        await runtime.runner.shutdown()
        await needs.services()?.pool.remove(id)
        needs.stoppedIdle(id)
        return true
    }

    // MARK: Commands left running (ADR 0225)

    func stopCommand(_ command: String, in id: SessionID) async {
        guard let runtime = running(id) else { return }
        do { try await runtime.runner.stopCommand(command) } catch { needs.show("Couldn't stop the command: \(error)") }
    }

    func stopAllCommands(in id: SessionID) {
        for command in runtimes[id]?.runningCommands ?? [] where !command.isStopping {
            Task { await stopCommand(command.id, in: id) }
        }
    }
}
