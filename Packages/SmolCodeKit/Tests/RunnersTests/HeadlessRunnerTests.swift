import AppCore
import Foundation
import Processes
import TestFixtures
import Testing
@testable import Runners

// MARK: - Decoding

@Test func decodesTheRecordedHeadlessTurn() throws {
    let events = try fixtureLines("headless-turn.jsonl").map(HeadlessEvent.init(line:))
    #expect(events.count == 13)
    #expect(!events.contains { if case .unsupported = $0 { true } else { false } })

    guard case .initialized(let info) = events[0] else { Issue.record("no init"); return }
    #expect(info.sessionID == "2425ce01-42e8-5690-a780-adbc8f6f0492")
    #expect(info.model == "claude-haiku-5-5")
    #expect(info.cwd == "/Users/test/code/repo-a")
    #expect(info.claudeCodeVersion == "2.1.332")
    #expect(info.slashCommands.contains("compact") && info.slashCommands.contains("zebra-skill"))
    #expect(info.terminalSlashCommands == ["doctor", "color", "focus", "reload-plugins"])

    guard case .status(let status) = events[1] else { Issue.record("no status"); return }
    #expect(status.status == "requesting")

    // Text deltas grouped by api_message_id give the streamed text.
    var text: [String: String] = [:]
    for case .streamEvent(let e) in events {
        if case .textDelta(_, let t) = e.kind { text[e.apiMessageID ?? "", default: ""] += t }
    }
    #expect(text == ["msg_stream01": "Running it now."])

    let assistants = events.compactMap { if case .assistant(let m) = $0 { m } else { nil } }
    #expect(assistants.map(\.uuid) == ["5bec8bfc-d75d-57d0-96e5-1ab4a30ac9b8", "e8ba8823-b5c6-5454-b318-f6b3e162e396"])
    #expect(assistants.allSatisfy { $0.messageID == "msg_stream01" })
    #expect(assistants[1].contentBlocks.first?["type"] == "tool_use")

    guard case .user(let toolResult) = events[10] else { Issue.record("no user line"); return }
    #expect(toolResult.uuid == "46314c30-35e0-508a-8ac1-f387d88f2fe3")
    guard case .rateLimit(let info2) = events[11] else { Issue.record("no rate limit"); return }
    #expect(info2["status"] == "allowed")
    guard case .result(let result) = events[12] else { Issue.record("no result"); return }
    #expect(result.subtype == "success" && !result.isError && result.numTurns == 2)
    #expect(result.totalCostUSD == 0.0052)
    #expect(result.contextWindows == ["claude-haiku-5-5": 1_000_000])
}

@Test func decodingIsLenient() {
    #expect(HeadlessEvent(line: "not json") == .unsupported(type: nil, line: "not json"))
    #expect(HeadlessEvent(line: "[1,2]") == .unsupported(type: nil, line: "[1,2]"))
    let unknown = #"{"type":"brand_new","x":1}"#
    #expect(HeadlessEvent(line: unknown) == .unsupported(type: "brand_new", line: unknown))
    let thinking = #"{"type":"system","subtype":"thinking_tokens","n":5}"#
    #expect(HeadlessEvent(line: thinking) == .unsupported(type: "system", line: thinking))
    let denied = #"{"type":"system","subtype":"permission_denied","tool_name":"Write","tool_use_id":"t","message":"no"}"#
    guard case .permissionDenied(let d) = HeadlessEvent(line: denied) else { Issue.record("not denied"); return }
    #expect(d.toolName == "Write" && d.toolUseID == "t" && d.message == "no")
    let delta = #"{"type":"stream_event","api_message_id":"m","event":{"type":"content_block_delta","index":1,"delta":{"type":"thinking_delta","thinking":"hm"}}}"#
    guard case .streamEvent(let e) = HeadlessEvent(line: delta) else { Issue.record("not a stream event"); return }
    #expect(e.kind == .thinkingDelta(index: 1, thinking: "hm") && e.apiMessageID == "m")
}

@Test func stdinMessageFormats() throws {
    #expect(try json(HeadlessInput.userMessage("Fix the \"test\"\nnow").encodedLine())
            == json(#"{"type":"user","message":{"role":"user","content":"Fix the \"test\"\nnow"}}"#))
    #expect(!(try HeadlessInput.userMessage("a\nb").encodedLine()).contains("\n"))
    // Images first, then the text, like the desktop app (ADR 0170); no text block when there's no text.
    let image = PromptImage(mediaType: "image/png", data: Data([1, 2, 3]))
    #expect(try json(HeadlessInput.userMessage("what is this", images: [image]).encodedLine())
            == json(#"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AQID"}},{"type":"text","text":"what is this"}]}}"#))
    #expect(try json(HeadlessInput.userMessage("", images: [image]).encodedLine())
            == json(#"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AQID"}}]}}"#))
    #expect(try json(HeadlessInput.interrupt(requestID: "r1").encodedLine())
            == json(#"{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}"#))
}

// MARK: - Runner over an in-memory process

@MainActor
@Test func replaysAHeadlessTurnIntoEventsAndStates() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    var states = runner.state.makeAsyncIterator()
    var events = runner.events.makeAsyncIterator()
    let id = SessionID("2425ce01-42e8-5690-a780-adbc8f6f0492")

    try await runner.start(.new(id), cwd: dir)
    #expect(launcher.launched.map(\.launch) == [.new(id)])
    #expect(launcher.launched.first?.cwd == dir)
    #expect(await states.next() == .idle)
    #expect(runner.nextLaunch == .new(id)) // nothing sent yet: no JSONL, so no --resume

    try await runner.send("Run echo hi")
    #expect(try launcher.connection.written.map(json)
            == [try json(#"{"type":"user","message":{"role":"user","content":"Run echo hi"}}"#)])
    #expect(await states.next() == .running)
    #expect(runner.nextLaunch == .resume(id))

    let lines = try fixtureLines("headless-turn.jsonl")
    for line in lines { launcher.connection.emit(line) }
    var received: [HeadlessEvent] = []
    for _ in lines { if let e = await events.next() { received.append(e) } }
    #expect(received == lines.map(HeadlessEvent.init(line:)))
    #expect(await states.next() == .idle)
    #expect(runner.initInfo?.terminalSlashCommands.contains("doctor") == true)

    await runner.shutdown()
    #expect(await states.next() == .exited(status: 0))
    #expect(runner.failure == nil)
    // The lock was released: another acquirer gets it.
    guard case .acquired(let lease) = try makeLock(dir).acquire(id) else { Issue.record("lock not released"); return }
    lease.release()
}

@MainActor
@Test func controlChannelRoundTripsMatchTheRecording() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir), makeRequestID: { "int-1" })
    try await runner.start(.resume(SessionID("3e5bd222-7470-57e2-9f0f-4217084f5a35")), cwd: dir)
    try await runner.send("go")
    let connection = launcher.connection
    let recorded = try fixtureLines("control-channel.jsonl").map(json)
    let expectedOut = recorded.filter { $0["direction"] == "out" }.compactMap { $0["line"] }
    var events = runner.events.makeAsyncIterator()

    @MainActor func receive(_ index: Int) async throws -> HeadlessEvent? {
        let line = try #require(recorded[index]["line"])
        connection.emit(try encode(line))
        return await events.next(isolation: MainActor.shared)
    }
    @MainActor func request(_ index: Int) async throws -> ToolPermissionRequest {
        guard case .controlRequest(let r) = try await receive(index), case .canUseTool(let p) = r.body else {
            throw RunnerError.unknownRequest("line \(index)")
        }
        #expect(runner.currentState == .awaitingApproval)
        #expect(runner.pendingRequests.map(\.requestID) == [p.requestID])
        return p
    }

    // r1: allow a Write with its input unchanged.
    let write = try await request(0)
    #expect(write.toolName == "Write" && write.description == "hello.txt" && write.toolUseID == "toolu_w1")
    #expect(write.permissionSuggestions.first?["mode"] == "acceptEdits")
    try await runner.respond(to: write.requestID, with: .allow(write))
    #expect(runner.currentState == .running && runner.pendingRequests.isEmpty)

    // r2: deny a Bash command with a message.
    let bash = try await request(2)
    try await runner.respond(to: bash.requestID, with: .deny(message: "Denied by user"))

    // r3: AskUserQuestion, answered via updatedInput.answers.
    let question = try await request(4)
    #expect(question.isQuestion && question.requiresUserInteraction)
    try await runner.respond(to: question.requestID,
                             with: .answer(question, answers: ["Which color do you prefer?": "Blue"]))

    // r4: ExitPlanMode approval.
    let plan = try await request(6)
    #expect(plan.plan != nil && plan.requiresUserInteraction)
    try await runner.respond(to: plan.requestID, with: .allow(updatedInput: ["plan": plan.input["plan"]!]))

    // Interrupt: a control message, never SIGINT. The process stays alive.
    try await runner.interrupt()
    #expect(!connection.terminated)

    let written = try connection.written.dropFirst().map(json) // skip the prompt
    #expect(written == expectedOut)

    guard case .controlResponse(let ack) = try await receive(9) else { Issue.record("no ack"); return }
    #expect(ack.requestID == "int-1" && ack.subtype == "success")
    #expect(runner.currentState == .running)
    guard case .result = try await receive(10) else { Issue.record("no result"); return }
    #expect(runner.currentState == .idle)
    #expect(runner.isProcessRunning)

    await #expect(throws: RunnerError.unknownRequest("r1")) {
        try await runner.respond(to: "r1", with: .deny(message: "late"))
    }
    await runner.shutdown()
}

@MainActor
@Test func sendingWithoutAProcessThrows() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let runner = HeadlessRunner(launcher: InMemoryLauncher(), lock: try makeLock(dir))
    await #expect(throws: RunnerError.notRunning(nil)) { try await runner.send("hi") }
}

@MainActor
@Test func lockedSessionDoesNotStart() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = SessionID(UUID().uuidString.lowercased())
    guard case .acquired(let held) = try makeLock(dir).acquire(id) else { Issue.record("no lock"); return }
    defer { held.release() }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    await #expect(throws: RunnerError.sessionLocked(id, .lockedByAnotherInstance)) {
        try await runner.start(.resume(id), cwd: dir)
    }
    #expect(launcher.launched.isEmpty)
}

// MARK: - Real process (a fake `claude` script)

@Suite(.serialized) struct HeadlessProcessTests {
    /// A fake `claude`: records its arguments, waits for the first stdin line, prints the fixture, then
    /// records every further stdin line until stdin closes (when `claude -p` exits).
    func script(in dir: URL, body: String) throws -> URL {
        let url = dir.appending(path: "claude")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url
    }

    @MainActor
    @Test func runsTheFakeClaudeAcrossATurnAndShutsDown() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = Fixtures.streams.appending(path: "headless-turn.jsonl").path
        let exe = try script(in: dir, body: """
            printf '%s\\n' "$@" > "\(dir.path)/args.txt"
            IFS= read -r first; printf '%s\\n' "$first" > "\(dir.path)/stdin.txt"
            cat '\(fixture)'
            while IFS= read -r line; do printf '%s\\n' "$line" >> "\(dir.path)/stdin.txt"; done
            exit 0
            """)
        let ledgerDir = dir.appending(path: "support")
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: ledgerDir), gracePeriod: .seconds(1),
                                           log: { _ in })
        let runner = HeadlessRunner(launcher: SupervisedHeadlessLauncher(supervisor: supervisor, executable: exe),
                                    lock: try makeLock(dir))
        let id = SessionID(UUID().uuidString.lowercased())
        try await runner.start(.new(id), cwd: dir)
        let pid = try #require(await supervisor.runningSessions[id]?.pid)

        try await runner.send("hello")
        #expect(await eventually { runner.currentState == .running })
        #expect(await eventually { runner.currentState == .idle && runner.initInfo != nil })
        try await runner.interrupt()

        await runner.shutdown()
        #expect(runner.currentState == .exited(status: 0))
        #expect(runner.failure == nil)
        #expect(kill(pid, 0) == -1)
        #expect(await supervisor.runningSessions.isEmpty)
        // The supervisor removes the Ledger row right after the confirmed exit (asynchronously).
        let ledger = FileProcessLedger(directory: ledgerDir)
        var ledgerEmpty = false
        for _ in 0..<200 where !ledgerEmpty {
            ledgerEmpty = (try? Data(contentsOf: ledger.fileURL))
                .flatMap { try? JSONDecoder().decode([LedgerEntry].self, from: $0) }?.isEmpty ?? true
            if !ledgerEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(ledgerEmpty)

        let args = try String(contentsOf: dir.appending(path: "args.txt"), encoding: .utf8)
        #expect(args.split(separator: "\n").map(String.init) == HeadlessCommand(launch: .new(id), cwd: dir).arguments)
        let stdin = try String(contentsOf: dir.appending(path: "stdin.txt"), encoding: .utf8)
            .split(separator: "\n").map { try json(String($0)) }
        #expect(stdin.count == 2)
        #expect(stdin[0] == (try json(#"{"type":"user","message":{"role":"user","content":"hello"}}"#)))
        #expect(stdin[1]["request"]?["subtype"] == "interrupt")
    }

    @MainActor
    @Test func rejectedPermissionPromptToolFlagIsReported() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // What CLI 2.1.332 prints for an unknown flag (cli-facts).
        let exe = try script(in: dir, body: "echo \"error: unknown option '--permission-prompt-tool'\" >&2; exit 1")
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir), gracePeriod: .seconds(1),
                                           log: { _ in })
        let runner = HeadlessRunner(launcher: SupervisedHeadlessLauncher(supervisor: supervisor, executable: exe),
                                    lock: try makeLock(dir))
        let id = SessionID(UUID().uuidString.lowercased())
        try await runner.start(.new(id), cwd: dir)
        #expect(await eventually { runner.currentState == .exited(status: 1) })
        guard case .permissionPromptToolRejected(let stderr) = runner.failure else {
            Issue.record("unexpected failure \(String(describing: runner.failure))"); return
        }
        #expect(stderr.contains("unknown option"))
        await #expect(throws: RunnerError.notRunning(runner.failure)) { try await runner.send("hi") }
        #expect(await supervisor.runningSessions.isEmpty)
        // The lock was released with the process.
        guard case .acquired(let lease) = try makeLock(dir).acquire(id) else { Issue.record("lock kept"); return }
        lease.release()
    }
}

@Test func exitClassification() {
    let flag = HeadlessExit(status: .exited(code: 1), stderr: "error: unknown option '--permission-prompt-tool'\n")
    #expect(HeadlessFailure.classify(flag, sawOutput: false) == .permissionPromptToolRejected(stderr: flag.stderr))
    let other = HeadlessExit(status: .exited(code: 1), stderr: "error: unknown option '--include-partial-messages'")
    #expect(HeadlessFailure.classify(other, sawOutput: false) == .unknownOption(stderr: other.stderr))
    let crash = HeadlessExit(status: .exited(code: 2), stderr: "boom")
    #expect(HeadlessFailure.classify(crash, sawOutput: false) == .exitedBeforeOutput(status: .exited(code: 2), stderr: "boom"))
    #expect(HeadlessFailure.classify(crash, sawOutput: true) == nil)
    #expect(HeadlessFailure.classify(HeadlessExit(status: .exited(code: 0), stderr: ""), sawOutput: false) == nil)
    #expect(HeadlessFailure.classify(HeadlessExit(status: .signaled(signal: 15), stderr: ""), sawOutput: false) == nil)
}

/// A `claude -p` that ends in the middle of a turn, whatever its status: the user has to hear of it. Between turns it's no failure.
@MainActor
@Test(arguments: [(Processes.ExitStatus.exited(code: 1), true), (.exited(code: 0), true), (.signaled(signal: 9), true), (.exited(code: 1), false)])
func aProcessThatEndsDuringATurnIsAFailure(status: Processes.ExitStatus, during: Bool) async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    try await runner.start(.new(SessionID(UUID().uuidString.lowercased())), cwd: dir)
    try await runner.send("Hi")
    let lines = try fixtureLines("headless-turn.jsonl")
    for line in during ? Array(lines.prefix(1)) : lines { launcher.connection.emit(line) }
    #expect(await eventually { runner.currentState == (during ? .running : .idle) })
    launcher.connection.exit(HeadlessExit(status: status, stderr: "warming up\nout of memory\n"))
    #expect(await eventually { if case .exited = runner.currentState { true } else { false } })
    #expect((runner.failureText != nil) == during)
    if during { #expect(runner.failureText?.contains("out of memory") == true) }
}

@MainActor
@Test func launchArgumentsAreAskedForOnEveryStart() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    var flags = ["--strict-mcp-config"]
    runner.launchArguments = { _ in flags }
    let id = SessionID("2425ce01-42e8-5690-a780-adbc8f6f0492")
    try await runner.start(.new(id), cwd: dir)
    #expect(launcher.launched.last?.arguments.suffix(1) == ["--strict-mcp-config"])
    await runner.shutdown()
    flags = []
    try await runner.start(.new(id), cwd: dir)
    #expect(launcher.launched.last?.arguments.contains("--strict-mcp-config") == false)
}

@MainActor
@Test func controlRequestsAwaitTheirResponse() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    try await runner.start(.new(SessionID("2425ce01-42e8-5690-a780-adbc8f6f0492")), cwd: dir)

    // Answer whatever request was written last, the way the CLI does.
    var answered = 0
    func answer(_ body: String, subtype: String = "success") async throws {
        // Wait for the next request line (not one answered already).
        for _ in 0..<200 where launcher.connection.written.count <= answered {
            try await Task.sleep(for: .milliseconds(5))
        }
        answered = launcher.connection.written.count
        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(launcher.connection.written.last!.utf8))
        let id = sent["request_id"]!.stringValue!
        launcher.connection.emit(#"{"type":"control_response","response":{"subtype":"\#(subtype)","request_id":"\#(id)",\#(body)}}"#)
    }

    let usage = Task { try await runner.contextUsage() }
    try await answer(#""response":{"totalTokens":18361,"maxTokens":1000000}"#)
    let total = try await usage.value["totalTokens"]?.doubleValue
    #expect(total == 18361)
    let sent = try JSONDecoder().decode(JSONValue.self, from: Data(launcher.connection.written.last!.utf8))
    #expect(sent["request"]?["subtype"]?.stringValue == "get_context_usage")

    let model = Task { try await runner.setModel("sonnet") }
    try await answer(#""error":"unknown model""#, subtype: "error")
    // The CLI's error comes back as the thrown error (not a timeout).
    await #expect(throws: RunnerError.controlFailed("set_model", "unknown model")) { try await model.value }

    // A pending request fails when the process exits instead of hanging.
    let pending = Task { try await runner.request("get_context_usage", timeout: .seconds(30)) }
    for _ in 0..<100 where launcher.connection.written.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
    launcher.connection.exit(HeadlessExit(status: .exited(code: 0), stderr: ""))
    await #expect(throws: RunnerError.self) { _ = try await pending.value }
}
