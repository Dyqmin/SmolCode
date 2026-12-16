import AppCore
import AppKit
import Foundation
import Processes
import SwiftTerm
import Synchronization
import Testing
@testable import Runners

// The real `claude` is never spawned: an in-memory PTY, or a fake `claude` script that writes OSC 7501
// program status reports into a real PTY.

/// An in-memory PTY: the test emits output and reads what the Runner wrote.
final class InMemoryTerminal: TerminalConnection {
    let output: AsyncStream<[UInt8]>
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private struct State {
        var written: [UInt8] = []
        var sizes: [String] = []
        var interrupts = 0
        var exit: Processes.ExitStatus?
        var waiters: [CheckedContinuation<Processes.ExitStatus?, Never>] = []
    }
    private let state = Mutex(State())

    init() { (output, continuation) = AsyncStream.makeStream(of: [UInt8].self) }

    var written: String { state.withLock { String(decoding: $0.written, as: UTF8.self) } }
    var sizes: [String] { state.withLock { $0.sizes } }
    var interrupts: Int { state.withLock { $0.interrupts } }

    func emit(_ text: String) { continuation.yield(Array(text.utf8)) }

    func exit(_ status: Processes.ExitStatus) {
        continuation.finish()
        let waiters = state.withLock { s -> [CheckedContinuation<Processes.ExitStatus?, Never>] in
            guard s.exit == nil else { return [] }
            s.exit = status
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume(returning: status) }
    }

    func write(_ bytes: [UInt8]) { state.withLock { $0.written += bytes } }
    func resize(columns: UInt16, rows: UInt16) { state.withLock { $0.sizes.append("\(columns)x\(rows)") } }
    func interrupt() { state.withLock { $0.interrupts += 1 } }

    func waitForExit() async -> Processes.ExitStatus? {
        await withCheckedContinuation { c in
            let done = state.withLock { s -> Processes.ExitStatus?? in
                if let e = s.exit { return .some(e) }
                s.waiters.append(c)
                return .none
            }
            if let done { c.resume(returning: done) }
        }
    }

    func terminate() async { exit(.signaled(signal: SIGHUP)) }
}

final class InMemoryTerminalLauncher: TerminalLaunching {
    let connection = InMemoryTerminal()
    private let commands = Mutex<[TerminalCommand]>([])
    var launched: [TerminalCommand] { commands.withLock { $0 } }

    func launch(_ command: TerminalCommand) async throws -> any TerminalConnection {
        commands.withLock { $0.append(command) }
        return connection
    }
}

/// An OSC 7501 report, as the TUI writes it (BEL-terminated, cli-facts.md).
func status(_ body: String) -> String { "\u{1b}]7501;\(body)\u{07}" }

/// Text currently in the terminal (scrollback included).
@MainActor
func terminalText(_ view: TerminalView) -> String {
    view.selectAll()
    defer { view.selectNone() }
    return view.getSelection() ?? ""
}

// MARK: - Command line

@Test func terminalCommandLine() {
    let cwd = URL(fileURLWithPath: "/repo")
    #expect(TerminalCommand(launch: .new(SessionID("abc")), cwd: cwd).arguments == ["--session-id", "abc"])
    #expect(TerminalCommand(launch: .resume(SessionID("abc")), cwd: cwd, extraArguments: ["/doctor"]).arguments
            == ["--resume", "abc", "/doctor"])
}

// MARK: - Attention mapping (ADR 0164)

@Test func programStatusMapsToAttention() {
    var t = ProgramStatusTracker()
    #expect(t.apply(.idle) == .idle)
    #expect(t.apply(.working) == .working)
    #expect(t.apply(.blocked) == .needsYou)
    #expect(t.apply(.working) == .working)
    #expect(t.apply(.done) == .doneUnreviewed)
    // Idle, a cleared record or none after a finished turn: still not reviewed.
    #expect(t.apply(.idle) == .doneUnreviewed)
    #expect(t.apply(nil) == .doneUnreviewed)
    t.markReviewed()
    #expect(t.state == .idle)
    #expect(t.apply(.error) == .doneUnreviewed)
}

@Test func deniedOrInterruptedTurnsEndIdle() {
    var t = ProgramStatusTracker()
    t.apply(.working)
    t.apply(.blocked)
    #expect(t.apply(.idle) == .idle) // denied (Esc): the TUI reports idle, no done
    t.apply(.working)
    #expect(t.apply(.idle) == .idle) // interrupted
}

@Test func processEndClearsNeedsYouButKeepsDone() {
    var t = ProgramStatusTracker()
    t.apply(.blocked)
    t.processEnded()
    #expect(t.state == .idle)
    t.apply(.done)
    t.processEnded()
    #expect(t.state == .doneUnreviewed)
}

@MainActor
@Test func centerTracksSessionsSeparately() {
    let center = TerminalAttentionCenter()
    center.receive(.blocked, for: SessionID("a"))
    center.receive(.done, for: SessionID("b"))
    #expect(center.attention == [SessionID("a"): .needsYou, SessionID("b"): .doneUnreviewed])
    center.markReviewed(SessionID("b"))
    #expect(center.state(of: SessionID("b")) == .idle)
    #expect(center.attention[SessionID("b")] == nil)
    center.markReviewed(SessionID("never-seen"))
    #expect(center.attention.count == 1)
}

@Test func keyRouting() {
    let esc = KeyRouting.escapeKeyCode
    #expect(KeyRouting.goesToTerminal(.control, keyCode: 8))           // ^C
    #expect(KeyRouting.goesToTerminal([.control, .shift], keyCode: 48)) // ^⇧Tab
    #expect(KeyRouting.goesToTerminal([.control, .option], keyCode: 0))
    #expect(KeyRouting.goesToTerminal([], keyCode: esc))
    #expect(!KeyRouting.goesToTerminal(.command, keyCode: 8))          // ⌘C: the app menu
    #expect(!KeyRouting.goesToTerminal([.command, .control], keyCode: 3))
    #expect(!KeyRouting.goesToTerminal(.command, keyCode: esc))
    #expect(!KeyRouting.goesToTerminal([], keyCode: 0))                // plain keys follow the normal path
}

// MARK: - Runner (in-memory PTY)

@MainActor
@Test func terminalRunnerLifecycleWithProgramStatus() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let center = TerminalAttentionCenter()
    let launcher = InMemoryTerminalLauncher()
    let runner = EmbeddedTerminalRunner(launcher: launcher, lock: try makeLock(dir), attentionCenter: center)
    let id = SessionID(UUID().uuidString.lowercased())
    let view = runner.terminalView

    try await runner.start(.new(id), cwd: dir)
    #expect(runner.currentState == .idle)
    #expect(launcher.launched.first?.arguments == ["--session-id", id.rawValue]) // nothing injected
    #expect(runner.nextLaunch == .new(id))

    // Output is fed to the Runner-owned view; typing goes to the PTY.
    launcher.connection.emit("Welcome to the fake TUI\r\n")
    #expect(await eventually { terminalText(view).contains("Welcome to the fake TUI") })
    view.send(txt: "x")
    #expect(launcher.connection.written == "x")

    // SwiftTerm answers the TUI's feature query, keeping its terminator.
    launcher.connection.emit(status("?"))
    #expect(await eventually { launcher.connection.written == "x\u{1b}]7501;?\u{07}" })

    // A hidden terminal is never typed into.
    await #expect(throws: RunnerError.terminalNotVisible) { try await runner.send("/doctor") }

    launcher.connection.emit(status("state=working:app=claude-code"))
    #expect(await eventually { runner.currentState == .running })
    #expect(runner.nextLaunch == .resume(id))
    launcher.connection.emit(status("state=blocked:app=claude-code:kind=permission:msg=YXBwcm92ZQ=="))
    #expect(await eventually { runner.currentState == .awaitingApproval })
    #expect(center.state(of: id) == .needsYou)
    // Child records (background tasks) don't change the Session's state.
    launcher.connection.emit(status("state=working:id=bg"))
    launcher.connection.emit(status("state=working:app=claude-code"))
    #expect(await eventually { runner.currentState == .running })
    launcher.connection.emit(status("state=done:app=claude-code"))
    #expect(await eventually { runner.currentState == .idle })
    #expect(center.state(of: id) == .doneUnreviewed)

    try await runner.interrupt()
    #expect(launcher.connection.interrupts == 1)

    await runner.shutdown()
    #expect(runner.currentState == .exited(status: nil))
    #expect(center.state(of: id) == .doneUnreviewed)
    await #expect(throws: RunnerError.notRunning(nil)) { try await runner.interrupt() }
    // The lock was released with the process.
    guard case .acquired(let lease) = try makeLock(dir).acquire(id) else { Issue.record("lock kept"); return }
    lease.release()
    // Scrollback survives the process.
    #expect(terminalText(view).contains("Welcome to the fake TUI"))
}

@MainActor
@Test func runnerWithoutACenterStillTracksItsState() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryTerminalLauncher()
    let runner = EmbeddedTerminalRunner(launcher: launcher, lock: try makeLock(dir))
    try await runner.start(.new(SessionID(UUID().uuidString.lowercased())), cwd: dir)
    launcher.connection.emit(status("state=blocked:kind=question"))
    #expect(await eventually { runner.currentState == .awaitingApproval })
    launcher.connection.emit(status("state=idle"))
    #expect(await eventually { runner.currentState == .idle })
    await runner.shutdown()
}

@MainActor
@Test func sendTypesALineOnlyWhenVisibleAndIdle() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let center = TerminalAttentionCenter()
    let launcher = InMemoryTerminalLauncher()
    let runner = EmbeddedTerminalRunner(launcher: launcher, lock: try makeLock(dir), attentionCenter: center)
    let id = SessionID(UUID().uuidString.lowercased())
    try await runner.start(.resume(id), cwd: dir)
    #expect(launcher.launched.first?.arguments == ["--resume", id.rawValue])

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let container = TerminalContainerView(frame: window.contentView!.bounds)
    window.contentView!.addSubview(container)
    container.host(runner.terminalView)
    #expect(runner.isTerminalVisible)

    launcher.connection.emit(status("state=working"))
    #expect(await eventually { runner.currentState == .running })
    await #expect(throws: RunnerError.sessionBusy) { try await runner.send("/doctor") }
    launcher.connection.emit(status("state=done"))
    #expect(await eventually { runner.currentState == .idle })
    try await runner.send("/doctor")
    #expect(launcher.connection.written.hasSuffix("/doctor\r"))
    container.host(nil)
    #expect(!runner.isTerminalVisible)
    await runner.shutdown()
}

@MainActor
@Test func surfaceReparentsTheRunnerOwnedView() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let runner = EmbeddedTerminalRunner(launcher: InMemoryTerminalLauncher(), lock: try makeLock(dir))
    let view = runner.terminalView
    view.feed(text: "line that must survive\r\n")
    let first = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    first.host(view)
    #expect(view.superview === first)
    // SwiftUI recreated the view: the new container takes the same instance before the old one is dismantled.
    let second = TerminalContainerView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    second.host(view)
    #expect(view.superview === second)
    first.host(nil) // dismantling the old container leaves the view where it is
    #expect(view.superview === second)
    #expect(runner.terminalView === view)
    #expect(await eventually { terminalText(view).contains("line that must survive") })
}

// MARK: - End to end: a fake `claude` in a real PTY reports its status

@Suite(.serialized) struct TerminalProcessTests {
    @MainActor
    @Test func programStatusFromThePTYProcessDrivesTheState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = TerminalAttentionCenter()

        // The fake `claude`: records its arguments, asks for support, then reports like the real TUI.
        let exe = dir.appending(path: "claude")
        try """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(dir.path)/args.txt"
            stty raw -echo
            printf '\\033]7501;?\\007'
            reply=$(dd bs=1 count=9 2>/dev/null | od -An -c | tr -d ' \\n')
            stty sane
            printf 'reply:%s\\n' "$reply" # sh's echo would turn \\a back into BEL
            printf '\\033]7501;state=working:app=claude-code\\007'
            printf '\\033]7501;state=blocked:app=claude-code:kind=permission\\007'
            IFS= read -r answer
            echo "answered:$answer"
            printf '\\033]7501;state=working:app=claude-code\\007'
            printf '\\033]7501;state=done:app=claude-code\\007'
            IFS= read -r wait
            """.write(to: exe, atomically: true, encoding: .utf8)
        chmod(exe.path, 0o755)

        let ledgerDir = dir.appending(path: "support")
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: ledgerDir), gracePeriod: .seconds(1),
                                           log: { _ in })
        let launcher = SupervisedTerminalLauncher(supervisor: supervisor, executable: exe,
                                                  hangUpGrace: .milliseconds(500))
        let runner = EmbeddedTerminalRunner(launcher: launcher, lock: try makeLock(dir), attentionCenter: center)
        let id = SessionID(UUID().uuidString.lowercased())
        try await runner.start(.new(id), cwd: dir)
        let pid = try #require(await supervisor.runningSessions[id]?.pid)

        // The process read SwiftTerm's answer to its query from the PTY: ESC ] 7501 ; ? BEL.
        #expect(await eventually { terminalText(runner.terminalView).contains("reply:033]7501;?\\a") })
        #expect(await eventually { runner.currentState == .awaitingApproval })
        #expect(center.state(of: id) == .needsYou)

        runner.terminalView.send(txt: "y\r") // the user answers in the terminal
        #expect(await eventually { terminalText(runner.terminalView).contains("answered:y") })
        #expect(await eventually { center.state(of: id) == .doneUnreviewed })
        #expect(runner.currentState == .idle)

        await runner.shutdown()
        #expect(runner.currentState == .exited(status: nil)) // SIGHUP
        #expect(kill(pid, 0) == -1)
        #expect(await supervisor.runningSessions.isEmpty)
        #expect(await eventually {
            ((try? Data(contentsOf: FileProcessLedger(directory: ledgerDir).fileURL))
                .flatMap { try? JSONDecoder().decode([LedgerEntry].self, from: $0) } ?? []).isEmpty
        })
        let args = try String(contentsOf: dir.appending(path: "args.txt"), encoding: .utf8)
        #expect(args.split(separator: "\n").map(String.init) == ["--session-id", id.rawValue])
        guard case .acquired(let lease) = try makeLock(dir).acquire(id) else { Issue.record("lock kept"); return }
        lease.release()
    }
}
