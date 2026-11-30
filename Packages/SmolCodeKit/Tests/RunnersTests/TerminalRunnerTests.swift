import AppCore
import AppKit
import Foundation
import Processes
import SwiftTerm
import Synchronization
import Testing
@testable import Runners

// The real `claude` is never spawned: an in-memory PTY, or a fake `claude` script that runs the same hook
// command the Runner injects.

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

func event(_ name: String, session: String = "s1", _ fields: [String: JSONValue] = [:]) -> HookEvent {
    var payload: [String: JSONValue] = ["hook_event_name": .string(name), "session_id": "cli-id"]
    payload.merge(fields) { $1 }
    return HookEvent(session: SessionID(session), name: HookEventName(rawValue: name), payload: .object(payload))
}

/// Text currently in the terminal (scrollback included).
@MainActor
func terminalText(_ view: TerminalView) -> String {
    view.selectAll()
    defer { view.selectNone() }
    return view.getSelection() ?? ""
}

/// A short socket path: `sockaddr_un` allows 103 bytes.
func shortSocketDir() throws -> URL {
    let dir = URL(fileURLWithPath: "/tmp").appending(path: "rt-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Command line and settings

@Test func terminalCommandLine() {
    let cwd = URL(fileURLWithPath: "/repo")
    #expect(TerminalCommand(launch: .new(SessionID("abc")), cwd: cwd).arguments == ["--session-id", "abc"])
    #expect(TerminalCommand(launch: .resume(SessionID("abc")), cwd: cwd, hookSettings: "{}").arguments
            == ["--resume", "abc", "--settings", "{}"])
}

@Test func hookSettingsJSONInjectsTheForwarderForEachEvent() throws {
    let settings = try TerminalHookSettings(socketURL: URL(fileURLWithPath: "/Users/x/Library/Application Support/SmolCode/hooks.sock"))
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(settings.json.utf8))
    let hooks = try #require(json["hooks"]?.objectValue)
    #expect(Set(hooks.keys) == ["PermissionRequest", "PostToolUse", "Stop", "Notification", "UserPromptSubmit"])
    for (_, groups) in hooks {
        let group = try #require(groups.arrayValue?.first)
        #expect(group["matcher"] == nil) // every tool, every notification type
        let handler = try #require(group["hooks"]?.arrayValue?.first)
        #expect(handler == ["type": "command", "command": .string(settings.command), "timeout": .number(5)])
    }
    #expect(settings.command == """
        /bin/sh -c '{ printf "%s\\n" "$\(AppIdentity.sessionMarkerEnvironmentKey)"; /bin/cat; } | /usr/bin/nc -U -w 2 \
        "/Users/x/Library/Application Support/SmolCode/hooks.sock" >/dev/null 2>&1; exit 0'
        """)
    #expect(!settings.json.contains("\n"))
}

@Test func hookSocketPathsAreValidated() {
    #expect(throws: HookListenerError.self) { try TerminalHookSettings(socketURL: URL(fileURLWithPath: "/tmp/it's.sock")) }
    let long = "/tmp/" + String(repeating: "a", count: 120) + ".sock"
    #expect(throws: HookListenerError.self) { try TerminalHookSettings(socketURL: URL(fileURLWithPath: long)) }
}

@Test func hookMessagesDecode() throws {
    let message = Data("abc-123\n{\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\",\"session_id\":\"x\"}".utf8)
    let event = try #require(HookEvent(message: message))
    #expect(event.session == SessionID("abc-123"))
    #expect(event.name == .notification)
    #expect(event.notificationType == "permission_prompt")
    #expect(event.cliSessionID == "x")
    #expect(HookEvent(message: Data("\n{\"hook_event_name\":\"Stop\"}".utf8)) == nil) // no Marker
    #expect(HookEvent(message: Data("abc\nnot json".utf8)) == nil)
    #expect(HookEvent(message: Data("abc\n{\"x\":1}".utf8)) == nil)
    #expect(HookEvent(message: Data("abc\n{\"hook_event_name\":\"SessionEnd\"}".utf8))?.name == .other("SessionEnd"))
}

// MARK: - Attention mapping

@Test func permissionRequestNeedsYouUntilTheToolRan() {
    var t = HookAttentionTracker()
    #expect(t.apply(event("UserPromptSubmit", ["prompt": "hi"])) == .working)
    #expect(t.apply(event("PermissionRequest", ["tool_name": "Write", "tool_input": ["file_path": "/a"]])) == .needsYou)
    // The late backup notification for the same prompt changes nothing.
    #expect(t.apply(event("Notification", ["notification_type": "permission_prompt"])) == .needsYou)
    #expect(t.pendingPrompts == 1)
    #expect(t.apply(event("PostToolUse", ["tool_name": "Write", "tool_input": ["file_path": "/a"]])) == .working)
    // A backup notification after the answer, in the same turn, is stale.
    #expect(t.apply(event("Notification", ["notification_type": "permission_prompt"])) == .working)
    #expect(t.apply(event("Stop")) == .doneUnreviewed)
    t.markReviewed()
    #expect(t.state == .idle)
}

@Test func parallelToolsClearOnlyTheirOwnPrompt() {
    var t = HookAttentionTracker()
    t.apply(event("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "make"]]))
    // A read-only tool that needed no permission finishes while the prompt is still on screen.
    #expect(t.apply(event("PostToolUse", ["tool_name": "Read", "tool_input": ["file_path": "/b"]])) == .needsYou)
    t.apply(event("PermissionRequest", ["tool_name": "Write", "tool_input": ["file_path": "/c"]]))
    #expect(t.apply(event("PostToolUse", ["tool_name": "Bash", "tool_input": ["command": "make"]])) == .needsYou)
    #expect(t.apply(event("PostToolUse", ["tool_name": "Write", "tool_input": ["file_path": "/c", "x": .number(1)]])) == .working)
}

@Test func notificationIsTheBackupWhenNoPermissionRequestArrived() {
    var t = HookAttentionTracker()
    t.apply(event("UserPromptSubmit"))
    #expect(t.apply(event("Notification", ["notification_type": "idle_prompt"])) == .working)
    #expect(t.apply(event("Notification", ["notification_type": "permission_prompt"])) == .needsYou)
    #expect(t.apply(event("PostToolUse", ["tool_name": "Write"])) == .working)
}

@Test func deniedPromptIsClearedByTheNextPromptOrStop() {
    var t = HookAttentionTracker()
    t.apply(event("PermissionRequest", ["tool_name": "Bash"]))
    // Denied: no PostToolUse. The user types the next prompt.
    #expect(t.apply(event("UserPromptSubmit")) == .working)
    #expect(t.pendingPrompts == 0)
    t.apply(event("PermissionRequest", ["tool_name": "Bash"]))
    #expect(t.apply(event("Stop")) == .doneUnreviewed)
    #expect(t.pendingPrompts == 0)
}

@Test func processEndClearsNeedsYouButKeepsDone() {
    var t = HookAttentionTracker()
    t.apply(event("PermissionRequest", ["tool_name": "Bash"]))
    t.processEnded()
    #expect(t.state == .idle)
    t.apply(event("Stop"))
    t.processEnded()
    #expect(t.state == .doneUnreviewed)
    #expect(t.apply(event("SessionEnd")) == .doneUnreviewed)
}

@MainActor
@Test func centerTracksSessionsSeparately() {
    let center = TerminalAttentionCenter()
    center.receive(event("PermissionRequest", session: "a", ["tool_name": "Bash"]))
    center.receive(event("Stop", session: "b"))
    #expect(center.attention == [SessionID("a"): .needsYou, SessionID("b"): .doneUnreviewed])
    #expect(center.unattributedEvents == 2)
    center.markReviewed(SessionID("b"))
    #expect(center.state(of: SessionID("b")) == .idle)
    #expect(center.attention[SessionID("b")] == nil)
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
@Test func terminalRunnerLifecycleWithHooks() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let center = TerminalAttentionCenter(hookSettings: try TerminalHookSettings(socketURL: URL(fileURLWithPath: "/tmp/h.sock")))
    let launcher = InMemoryTerminalLauncher()
    let runner = EmbeddedTerminalRunner(launcher: launcher, lock: try makeLock(dir), attentionCenter: center)
    let id = SessionID(UUID().uuidString.lowercased())
    let view = runner.terminalView

    try await runner.start(.new(id), cwd: dir)
    #expect(runner.currentState == .idle)
    #expect(launcher.launched.first?.arguments == ["--session-id", id.rawValue, "--settings", center.hookSettings!.json])
    #expect(runner.nextLaunch == .new(id))

    // Output is fed to the Runner-owned view; typing goes to the PTY.
    launcher.connection.emit("Welcome to the fake TUI\r\n")
    #expect(await eventually { terminalText(view).contains("Welcome to the fake TUI") })
    view.send(txt: "x")
    #expect(launcher.connection.written == "x")

    // A hidden terminal is never typed into.
    await #expect(throws: RunnerError.terminalNotVisible) { try await runner.send("/doctor") }

    center.receive(event("UserPromptSubmit", session: id.rawValue))
    #expect(runner.currentState == .running)
    #expect(runner.nextLaunch == .resume(id))
    center.receive(event("PermissionRequest", session: id.rawValue, ["tool_name": "Write"]))
    #expect(runner.currentState == .awaitingApproval)
    #expect(center.state(of: id) == .needsYou)
    center.receive(event("PostToolUse", session: id.rawValue, ["tool_name": "Write"]))
    #expect(runner.currentState == .running)
    center.receive(event("Stop", session: id.rawValue))
    #expect(runner.currentState == .idle)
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

    center.receive(event("UserPromptSubmit", session: id.rawValue))
    await #expect(throws: RunnerError.sessionBusy) { try await runner.send("/doctor") }
    center.receive(event("Stop", session: id.rawValue))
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

// MARK: - End to end: a fake `claude` in a PTY runs the injected hook command

@Suite(.serialized) struct TerminalProcessTests {
    @MainActor
    @Test func hookCommandForwardsEventsFromThePTYProcessToTheListener() async throws {
        let dir = try makeTempDir()
        let socketDir = try shortSocketDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: socketDir)
        }
        let listener = HookListener(socketURL: socketDir.appending(path: "h.sock"))
        let center = try TerminalAttentionCenter(listener: listener)
        let hook = try #require(center.hookSettings).command

        // The fake `claude`: records its arguments, then fires hooks through the very same command.
        func fire(_ json: String) -> String { "printf '%s' '\(json)' | \(hook)" }
        let exe = dir.appending(path: "claude")
        try """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(dir.path)/args.txt"
            echo "fake tui ready"
            \(fire(#"{"hook_event_name":"UserPromptSubmit","session_id":"cli","prompt":"hi"}"#))
            \(fire(#"{"hook_event_name":"PermissionRequest","session_id":"cli","tool_name":"Write","tool_input":{"file_path":"/tmp/a"}}"#))
            IFS= read -r answer
            echo "answered:$answer"
            \(fire(#"{"hook_event_name":"PostToolUse","session_id":"cli","tool_name":"Write","tool_input":{"file_path":"/tmp/a"}}"#))
            \(fire(#"{"hook_event_name":"Stop","session_id":"cli"}"#))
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

        #expect(await eventually { terminalText(runner.terminalView).contains("fake tui ready") })
        #expect(await eventually { runner.currentState == .awaitingApproval })
        #expect(center.state(of: id) == .needsYou)

        runner.terminalView.send(txt: "y\r") // the user answers in the terminal
        #expect(await eventually { terminalText(runner.terminalView).contains("answered:y") })
        #expect(await eventually { center.state(of: id) == .doneUnreviewed })
        #expect(runner.currentState == .idle)
        #expect(center.unattributedEvents == 0)

        await runner.shutdown()
        #expect(runner.currentState == .exited(status: nil)) // SIGHUP
        #expect(kill(pid, 0) == -1)
        #expect(await supervisor.runningSessions.isEmpty)
        #expect(await eventually {
            ((try? Data(contentsOf: FileProcessLedger(directory: ledgerDir).fileURL))
                .flatMap { try? JSONDecoder().decode([LedgerEntry].self, from: $0) } ?? []).isEmpty
        })
        let args = try String(contentsOf: dir.appending(path: "args.txt"), encoding: .utf8)
        #expect(args.split(separator: "\n").map(String.init)
                == ["--session-id", id.rawValue, "--settings", center.hookSettings!.json])
        guard case .acquired(let lease) = try makeLock(dir).acquire(id) else { Issue.record("lock kept"); return }
        lease.release()
        listener.stop()
        #expect(!FileManager.default.fileExists(atPath: listener.socketURL.path))
    }

    @Test func listenerRefusesASocketAnotherInstanceIsUsing() throws {
        let socketDir = try shortSocketDir()
        defer { try? FileManager.default.removeItem(at: socketDir) }
        let url = socketDir.appending(path: "h.sock")
        let first = HookListener(socketURL: url)
        try first.start()
        #expect(throws: HookListenerError.inUse(url.path)) { try HookListener(socketURL: url).start() }
        first.stop()
        // A stale socket file (no listener) is replaced.
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let second = HookListener(socketURL: url)
        try second.start()
        second.stop()
    }
}
