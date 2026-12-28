import AppCore
import Foundation
import Git
import Observation
import Processes
@testable import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI
import Runners

/// An in-memory PTY that says nothing and exits when it's closed.
final class SilentTerminal: TerminalConnection {
    let output: AsyncStream<[UInt8]>
    private let end: AsyncStream<[UInt8]>.Continuation
    private let exited = Mutex(false)
    init() { (output, end) = AsyncStream.makeStream(of: [UInt8].self) }
    func write(_ bytes: [UInt8]) {}
    func resize(columns: UInt16, rows: UInt16) {}
    func interrupt() {}
    func waitForExit() async -> Processes.ExitStatus? {
        while !exited.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }
        return .signaled(signal: SIGHUP)
    }
    func terminate() async {
        exited.withLock { $0 = true }
        end.finish()
    }
}

/// Launches `SilentTerminal`s, or fails, and can be held up.
final class FakeTerminals: TerminalLaunching {
    struct Failure: Error {}
    let fails = Mutex(false), held = Mutex(false)
    let last = Mutex<SilentTerminal?>(nil)
    private let commands = Mutex<[TerminalCommand]>([])
    var launched: [TerminalCommand] { commands.withLock { $0 } }

    func launch(_ command: TerminalCommand) async throws -> any TerminalConnection {
        commands.withLock { $0.append(command) }
        for _ in 0..<1000 where held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }  // a test that's wrong ends too
        if fails.withLock({ $0 }) { throw Failure() }
        let terminal = SilentTerminal()
        last.withLock { $0 = terminal }
        return terminal
    }
}

/// The terminal Strategy (ADR 0232), on a Claude Code Session. Nothing real is launched.
@MainActor
struct TerminalCoordinatorTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "terminal-\(UUID().uuidString)").resolvingSymlinksInPath()
    let model: AppModel
    let terminals = FakeTerminals(), headless = InMemoryLauncher()
    let id: SessionID

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                             inMemoryIndex: true, defaults: MemoryDefaults())
        model.harnesses.claude.launcher = headless
        model.harnesses.claude.terminalLauncher = terminals
        id = model.startNewSession(folder: root)
        model.setDraftHarness(.claudeCode, for: id)
    }

    private func end() async {
        await model.services.pool.shutdownAll()
        try? FileManager.default.removeItem(at: root)
    }

    /// `/exit`, or a crash: nobody closed it, and the views still have to hear of it.
    @Test(.timeLimit(.minutes(1))) func aTerminalThatEndsByItselfIsSeen() async throws {
        await model.terminals.open(id)
        #expect(model.terminals.isRunning(id))
        let changed = Mutex(false)
        withObservationTracking { _ = model.terminals[id]?.isProcessRunning } onChange: { changed.withLock { $0 = true } }
        await terminals.last.withLock { $0 }?.terminate()
        for _ in 0..<500 where model.terminals.isRunning(id) || !changed.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!model.terminals.isRunning(id) && changed.withLock { $0 })
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func aCommandRunsInTheTerminalItOpens() async throws {
        await model.terminals.run("/doctor", in: id)
        #expect(model.terminals.isRunning(id) && terminals.launched.last?.arguments.last == "/doctor")
        await end()
    }

    /// The launch refused before its arguments are made (every slot is busy), or it failed: the command was for that launch only.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aCommandThatCouldntRunIsntRunLater(refused: Bool) async throws {
        let busy = SessionID("busy")
        if refused {
            model.services.pool.policy.maxRunning = 1
            let other = HeadlessRunner(launcher: InMemoryLauncher(), lock: model.services.locks)
            try await model.services.pool.start(other, .new(busy), cwd: root)
            model.services.pool.pinned = [busy]
        } else {
            terminals.fails.withLock { $0 = true }
        }
        await model.terminals.run("/doctor", in: id)
        #expect(!model.terminals.isRunning(id) && model.processStatus?.hasPrefix("Couldn't start the terminal") == true)
        model.services.pool.pinned = []
        terminals.fails.withLock { $0 = false }
        await model.terminals.open(id)
        #expect(model.terminals.isRunning(id) && terminals.launched.last?.arguments.contains("/doctor") == false)
        await end()
    }

    // MARK: One process per Session, whichever Strategy runs it

    private func eventually(_ holds: () -> Bool) async throws { while !holds() { try await Task.sleep(for: .milliseconds(2)) } }

    /// A headless start that comes while git still switches the terminal's branch is refused: it's neither cut off nor in the way.
    @Test(.timeLimit(.minutes(1))) func aTerminalOnItsWayKeepsHeadlessOut() async throws {
        let repo = try TestRepo.make(in: root, branches: ["feature"]), git = try TestRepo.holdCheckouts(in: repo)
        let id = model.startNewSession(folder: repo)
        model.setDraftHarness(.claudeCode, for: id)
        model.drafts.setBranch("feature", worktree: false, for: id)
        let opening = Task { await model.terminals.open(id) }
        try await git.isReached()
        await #expect(throws: (any Error).self) { try await model.processes.start(id) }
        try git.letGo()
        await opening.value
        #expect(terminals.launched.count == 1 && headless.launched.isEmpty && model.terminals.isRunning(id))
        await end()
    }

    /// The pool keeps the terminal's Runner, so it's still stopped when the app quits.
    @Test(.timeLimit(.minutes(1))) func aRunningTerminalKeepsHeadlessOut() async throws {
        await model.terminals.open(id)
        await #expect(throws: (any Error).self) { try await model.processes.start(id) }
        #expect(headless.launched.isEmpty && model.services.pool.runner(for: id) === model.terminals[id])
        // Closed, the Session goes on headless.
        await model.terminals.close(id)
        #expect(try await model.processes.start(id).runner.isProcessRunning && !model.terminals.isRunning(id))
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func twoOpensAtOnceMakeOneTerminal() async throws {
        terminals.held.withLock { $0 = true }
        let first = Task { await model.terminals.open(id) }, second = Task { await model.terminals.open(id) }
        try await eventually { !terminals.launched.isEmpty }
        for _ in 0..<20 { await Task.yield() }
        #expect(model.processStatus == nil)
        // A command isn't typed into one that starts, nor lost without a word.
        await model.terminals.run("/doctor", in: id)
        #expect(model.processStatus?.hasPrefix("Couldn't run /doctor") == true)
        model.processStatus = nil
        terminals.held.withLock { $0 = false }
        await first.value
        await second.value
        #expect(terminals.launched.count == 1 && model.terminals.isRunning(id) && model.processStatus == nil)
        await end()
    }

    /// Back to native before the TUI is there: it doesn't run on unseen.
    @Test(.timeLimit(.minutes(1))) func closingATerminalOnItsWayStopsIt() async throws {
        terminals.held.withLock { $0 = true }
        let opening = Task { await model.terminals.open(id) }
        try await eventually { !terminals.launched.isEmpty }
        let closing = Task { await model.terminals.close(id) }
        await Task.yield()
        terminals.held.withLock { $0 = false }
        await opening.value
        await closing.value
        #expect(!model.terminals.isRunning(id) && !model.terminals.isShown)
        await end()
    }

    /// The terminal takes over an idle headless process, never one that starts.
    @Test(.timeLimit(.minutes(1))) func theTerminalTakesOverBetweenTurns() async throws {
        let start = Task { try await model.processes.start(id) }
        while !model.processes.isStarting(id) { await Task.yield() }
        await model.terminals.open(id)
        #expect(terminals.launched.isEmpty && model.processStatus?.hasPrefix("Couldn't switch") == true)
        let runtime = try await start.value
        #expect(runtime.runner.isProcessRunning)
        await model.terminals.open(id)
        #expect(!runtime.runner.isProcessRunning && model.terminals.isRunning(id))
        await end()
    }
}

/// A repository to check out in, and a way to act while git works.
enum TestRepo {
    /// `client-app`, on `main`, with the branches.
    static func make(in root: URL, branches: [String] = []) throws -> URL {
        let dir = root.appending(path: "client-app")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "one\n".write(to: dir.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["config", "commit.gpgsign", "false"], ["add", "."], ["commit", "-q", "-m", "one"]] + branches.map({ ["branch", $0] }) {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", dir.path] + args
            git.standardOutput = FileHandle.nullDevice
            git.standardError = FileHandle.nullDevice
            try git.run()
            git.waitUntilExit()
        }
        return dir
    }

    static func branch(of repo: URL) -> String? { GitRepo.find(containing: repo)?.currentBranch }

    /// A checkout that waits in its hook, the branch switched already, until it's let go (or 5 s: a test that's wrong ends too).
    struct Hold {
        let reached: URL, go: URL
        @MainActor func isReached() async throws {
            while !FileManager.default.fileExists(atPath: reached.path) { try await Task.sleep(for: .milliseconds(5)) }
        }
        func letGo() throws { try Data().write(to: go) }
    }

    static func holdCheckouts(in repo: URL) throws -> Hold {
        let hook = repo.appending(path: ".git/hooks/post-checkout"), hold = Hold(reached: repo.appending(path: ".git/reached"), go: repo.appending(path: ".git/go"))
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        touch '\(hold.reached.path)'
        for i in $(seq 250); do [ -e '\(hold.go.path)' ] && exit 0; sleep 0.02; done

        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        return hold
    }
}
