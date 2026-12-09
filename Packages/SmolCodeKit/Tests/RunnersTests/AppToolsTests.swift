import AppCore
import Foundation
import Processes
import Synchronization
import Testing
@testable import Runners

// App tools (ADR 0142): the registry's MCP answers and launch flags, and the headless Runner answering the
// CLI's `mcp_message`s. The wire is the one probed in cli-facts, "MCP servers hosted by the app".

private let turn = AppToolRegistry.standard(nextStep: true)
private let server = AppToolNames.server("turn")

@Test func namesComeFromTheAppIdentity() {
    #expect(server == AppIdentity.name.lowercased() + "_turn")
    #expect(AppToolNames.wrapUp == "mcp__\(server)__wrap_up")
    #expect(turn.automaticRules == [AppToolNames.wrapUp])
    #expect(AppToolRegistry.standard(nextStep: false).isEmpty)
}

@Test func declaresItsServersAsSDKServers() throws {
    let config = try json(turn.mcpConfig)
    #expect(config == ["mcpServers": [.init(stringLiteral: server): ["type": "sdk", "name": .string(server)]]])
}

@Test func answersTheMCPHandshakeListAndCall() {
    let initialize = turn.respond(server: server, message: [
        "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
    #expect(initialize["id"] == 0)
    #expect(initialize["result"]?["protocolVersion"] == "2025-06-18")
    #expect(initialize["result"]?["serverInfo"]?["name"] == .string(server))

    let list = turn.respond(server: server, message: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
    let tools = list["result"]?["tools"]?.arrayValue ?? []
    #expect(tools.count == 1)
    #expect(tools.first?["name"] == "wrap_up")
    #expect(tools.first?["_meta"]?["anthropic/alwaysLoad"] == true)
    #expect(tools.first?["inputSchema"]?["required"] == ["recap"])

    let call = turn.respond(server: server, message: [
        "jsonrpc": "2.0", "id": 2, "method": "tools/call",
        "params": ["name": "wrap_up", "arguments": ["recap": "Fixed it."]]])
    #expect(call["result"]?["isError"] == false)
    #expect(call["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.hasPrefix("Nothing is pending") == true)
}

@Test func theAnswerSaysWhetherACardShows() {
    #expect(AppTool.wrapUpResult(["recap": "Done."]).hasPrefix("Nothing is pending, so no card is drawn"))
    let card = AppTool.wrapUpResult(["recap": "Done.", "ask": "Ship it?", "answers": ["Yes", "Not yet"]])
    #expect(card.hasPrefix("Shown in the Next step card."))
    #expect(card.contains("Now write your final message"))
    // The reply came before the call: the answer says so, and says to stop.
    let late = AppTool.wrapUpResult(["recap": "Done.", "ask": "Ship it?"], replyWritten: true)
    #expect(late.contains("already written above") && late.contains("write nothing more"))
}

@MainActor
@Test func theRunnerTellsWrapUpWhetherTheReplyCameFirst() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    runner.appTools = { _ in turn }
    var events = runner.events.makeAsyncIterator()
    try await runner.start(.new(SessionID("2425ce01-42e8-5690-a780-adbc8f6f0494")), cwd: dir)
    func call(_ id: String) -> String {
        #"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"mcp_message","server_name":"\#(server)","message":{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"wrap_up","arguments":{"recap":"Done."}}}}}"#
    }
    let lines = [
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t0","content":"ok"}]}}"#,
        call("a"),
        #"{"type":"assistant","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"Here is the answer."}]}}"#,
        call("b"),
    ]
    for l in lines { launcher.connection.emit(l) }
    for _ in lines { _ = await events.next() }
    for _ in 0..<20 where launcher.connection.written.count < 2 { await Task.yield() }
    let texts = try launcher.connection.written.map(json).map {
        $0["response"]?["response"]?["mcp_response"]?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
    }
    #expect(texts.count == 2)
    #expect(texts.first?.contains("Now write your final message") == true)
    #expect(texts.last?.contains("already written above") == true)
    await runner.shutdown()
}

@Test func alwaysAnswersEvenWhenItCant() {
    // A notification gets an empty result; an unknown method, tool or server an error, never silence.
    #expect(turn.respond(server: server, message: ["jsonrpc": "2.0", "method": "notifications/initialized"])["result"] == [:])
    #expect(turn.respond(server: server, message: ["jsonrpc": "2.0", "id": 3, "method": "resources/list"])["error"] != nil)
    let noTool = turn.respond(server: server, message: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "nope"]])
    #expect(noTool["error"] != nil)
    #expect(turn.respond(server: "other", message: ["jsonrpc": "2.0", "id": 5, "method": "tools/list"])["error"] != nil)
}

@Test func connectorsLeaveTheAppsOwnServersOut() {
    let reply: JSONValue = ["mcpServers": [
        ["name": .string(server), "status": "connected", "source": "sdk", "scope": "dynamic"],
        ["name": "github", "status": "connected", "scope": "user"],
    ]]
    #expect(MCPServerStatus.list(reply).map(\.name) == ["github"])
}

@MainActor
@Test func theRunnerServesItsToolsAndAllowsThemWithoutACard() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    runner.appTools = { _ in turn }
    var events = runner.events.makeAsyncIterator()
    try await runner.start(.new(SessionID("2425ce01-42e8-5690-a780-adbc8f6f0493")), cwd: dir)

    let list = #"{"type":"control_request","request_id":"r1","request":{"subtype":"mcp_message","server_name":"\#(server)","message":{"jsonrpc":"2.0","id":1,"method":"tools/list"}}}"#
    let ask = #"{"type":"control_request","request_id":"r2","request":{"subtype":"can_use_tool","tool_name":"\#(AppToolNames.wrapUp)","input":{"recap":"Done."},"tool_use_id":"t1"}}"#
    launcher.connection.emit(list)
    launcher.connection.emit(ask)
    _ = await events.next()
    _ = await events.next()
    for _ in 0..<20 where launcher.connection.written.count < 2 { await Task.yield() }

    let written = try launcher.connection.written.map(json)
    #expect(written.count == 2)
    #expect(written.first?["response"]?["request_id"] == "r1")
    #expect(written.first?["response"]?["response"]?["mcp_response"]?["result"]?["tools"]?.arrayValue?.count == 1)
    #expect(written.last?["response"]?["request_id"] == "r2")
    #expect(written.last?["response"]?["response"]?["behavior"] == "allow")
    #expect(runner.pendingRequests.isEmpty)
    await runner.shutdown()
}

/// The real CLI, only on request (`SMOLCODE_REAL_CLI=/path/to/claude`; one small model turn, no transcript:
/// `--no-session-persistence`). Through the Runner's own code: the CLI loads our `wrap_up`, calls it without
/// asking, and gets our answer.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"] != nil), .timeLimit(.minutes(3)))
func realCLICallsOurWrapUp() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try "def add(a, b):\n    return a - b\n".write(to: dir.appending(path: "calc.py"), atomically: true, encoding: .utf8)
    let exe = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"]!)
    let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")),
                                       gracePeriod: .seconds(1), log: { _ in })
    let calls = Mutex<[JSONValue]>([])
    var wrapUp = AppTool.wrapUp
    let base = wrapUp.handler
    wrapUp.handler = { args, call in calls.withLock { $0.append(args) }; return base(args, call) }
    let tools = AppToolRegistry(servers: [AppToolServer(group: "turn", tools: [wrapUp])])
    let runner = HeadlessRunner(launcher: SupervisedHeadlessLauncher(supervisor: supervisor, executable: exe),
                                lock: try makeLock(dir))
    runner.appTools = { _ in tools }
    runner.launchArguments = { _ in
        ["--no-session-persistence", "--mcp-config", tools.mcpConfig] + MCPLaunchRules.arguments(deny: [], allow: tools.automaticRules)
    }
    var states = runner.state.makeAsyncIterator()
    try await runner.start(.new(SessionID(UUID().uuidString.lowercased())), cwd: dir)
    #expect(await states.next() == .idle)
    try await runner.send("Fix the bug in calc.py.")
    loop: while let s = await states.next() {
        switch s {
        case .awaitingApproval:
            for r in runner.pendingRequests {
                #expect(r.toolName != AppToolNames.wrapUp)
                try await runner.respond(to: r.requestID, with: .allow(r))
            }
        case .idle, .exited: break loop
        default: continue
        }
    }
    await runner.shutdown()
    let made = calls.withLock { $0 }
    print("WRAP_UP CALLS", made)
    #expect(made.count == 1)
    #expect(made.first?["recap"]?.stringValue?.isEmpty == false)
}
