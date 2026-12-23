import AppCore
import AppKit
import Foundation
import Processes
import Testing
@testable import Runners

/// The side pane's plain shells (ADR 0197).
@MainActor struct ShellTerminalTests {
    private func inMemory() -> (ShellTerminal, InMemoryTerminal) {
        let connection = InMemoryTerminal()
        return (ShellTerminal(folder: URL(fileURLWithPath: "/tmp")) { _, _ in connection }, connection)
    }

    @Test func itStartsOnceWhenItsViewHasASize() async {
        let (terminal, _) = inMemory()
        let container = TerminalContainerView()
        container.takesFocus = { false }
        container.onSized = { terminal.start() }
        container.host(terminal.view)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(terminal.state == .waiting)
        container.setFrameSize(NSSize(width: 600, height: 400))
        #expect(await eventually { terminal.state == .running })
    }

    @Test func anExitEndsItAndAFailureAtTheStartIsShown() async {
        let (ended, a) = inMemory()
        var told = false
        ended.onEnd = { told = true }
        ended.start()
        #expect(await eventually { ended.state == .running })
        a.exit(.exited(code: 0))
        #expect(await eventually { ended.state == .ended && told })

        let (broken, b) = inMemory()
        broken.start()
        #expect(await eventually { broken.state == .running })
        b.exit(.exited(code: 127))
        #expect(await eventually { if case .failed = broken.state { true } else { false } })
    }

    @Test func aRealShellRunsInItsFolderWithTheAccountAndEndsWhenClosed() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")),
                                           gracePeriod: .seconds(1), log: { _ in })
        // HOME: none of the user's startup files.
        let terminal = ShellTerminal(folder: dir, supervisor: supervisor, account: ["CLAUDE_CONFIG_DIR": "/account"],
                                     environment: ["SHELL": "/bin/zsh", "HOME": dir.path, "PATH": "/usr/bin:/bin"])
        terminal.view.setFrameSize(NSSize(width: 900, height: 400))
        terminal.start()
        #expect(await eventually { terminal.state == .running })
        let pid = try #require(await supervisor.runningSessions[terminal.id]?.pid)
        #expect(!terminal.runsProgram)
        terminal.view.send(txt: "echo \"at:${PWD##*/}:$CLAUDE_CONFIG_DIR:$TERM\"\r")
        #expect(await eventually { terminalText(terminal.view).contains("at:\(dir.lastPathComponent):/account:xterm-256color") })
        terminal.view.send(txt: "sleep 60\r")
        #expect(await eventually { terminal.runsProgram })
        await terminal.close()
        #expect(kill(pid, 0) == -1)
        #expect(await supervisor.runningSessions.isEmpty)
    }
}
