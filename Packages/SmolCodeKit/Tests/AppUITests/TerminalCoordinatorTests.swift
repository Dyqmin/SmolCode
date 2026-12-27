import AppCore
import Foundation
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
    private let commands = Mutex<[TerminalCommand]>([])
    var launched: [TerminalCommand] { commands.withLock { $0 } }

    func launch(_ command: TerminalCommand) async throws -> any TerminalConnection {
        commands.withLock { $0.append(command) }
        while held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }
        if fails.withLock({ $0 }) { throw Failure() }
        return SilentTerminal()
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
}
