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

@Test func answersTheMCPHandshakeListAndCall() async {
    let initialize = await turn.respond(server: server, message: [
        "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
    #expect(initialize["id"] == 0)
    #expect(initialize["result"]?["protocolVersion"] == "2025-06-18")
    #expect(initialize["result"]?["serverInfo"]?["name"] == .string(server))

    let list = await turn.respond(server: server, message: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
    let tools = list["result"]?["tools"]?.arrayValue ?? []
    #expect(tools.count == 1)
    #expect(tools.first?["name"] == "wrap_up")
    #expect(tools.first?["_meta"]?["anthropic/alwaysLoad"] == true)
    #expect(tools.first?["inputSchema"]?["required"] == ["recap"])

    let call = await turn.respond(server: server, message: [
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

    // A tool's answer may come after later requests' (handlers are async, ADR 0178): found by request ID.
    let written = try launcher.connection.written.map(json)
    #expect(written.count == 2)
    let listed = written.first { $0["response"]?["request_id"] == "r1" }
    let allow = written.first { $0["response"]?["request_id"] == "r2" }
    #expect(listed?["response"]?["response"]?["mcp_response"]?["result"]?["tools"]?.arrayValue?.count == 1)
    #expect(allow?["response"]?["response"]?["behavior"] == "allow")
    #expect(runner.pendingRequests.isEmpty)
    await runner.shutdown()
}

/// The nested Session tools (ADR 0205): long enough a timeout to wait for the user, the call's `tool_use` passed on, and a
/// call the CLI gives up on cancelled.
@MainActor
@Test func aCallTheCLIGivesUpOnIsCancelled() async throws {
    let started = Mutex<String?>(nil), cancelled = Mutex(false)
    let tools = AppToolRegistry.standard(nextStep: false, nestedSessions: NestedSessionTools(
        start: { call in
            started.withLock { $0 = call.toolUseID }
            try? await Task.sleep(for: .seconds(60))
            cancelled.withLock { $0 = Task.isCancelled }
            return ("late", true)
        }, dismiss: { _ in ("", false) }, message: { _ in ("", false) }, handOff: { _ in ("", false) }))
    let name = AppToolNames.server("session")
    #expect(try json(tools.mcpConfig)["mcpServers"]?[name]?["timeout"] == 604_800_000)
    #expect(Set(tools.automaticRules) == [AppToolNames.startSession, AppToolNames.handOff, AppToolNames.dismissTask, AppToolNames.messageSession])
    let session = try #require(tools.servers.first)
    #expect(session.tools.allSatisfy { $0.description.count < 2048 } && (session.instructions?.count ?? 0) < 2048)

    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    runner.appTools = { _ in tools }
    try await runner.start(.new(SessionID("2425ce01-42e8-5690-a780-adbc8f6f0493")), cwd: dir)
    func emit(_ id: String, _ message: String) {
        launcher.connection.emit(#"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"mcp_message","server_name":"\#(name)","message":\#(message)}}"#)
    }
    emit("r1", #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"start_session","arguments":{},"_meta":{"claudecode/toolUseId":"toolu_1"}}}"#)
    for _ in 0..<200 where started.withLock({ $0 }) == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(started.withLock { $0 } == "toolu_1")
    emit("r2", #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#)
    for _ in 0..<200 where !cancelled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(cancelled.withLock { $0 })
    await runner.shutdown()
}

/// What Codex can't do here isn't mentioned to it (ADR 0216).
@Test func codexsNestedToolsLeaveOutForks() throws {
    let none: NestedSessionTools.Handler = { _ in ("", false) }
    let tools = AppToolRegistry.standard(nextStep: true, nestedSessions: NestedSessionTools(harness: .codex, start: none, dismiss: none, message: none, handOff: none))
    let text = String(decoding: try JSONEncoder().encode(JSONValue.array(tools.codexTools)), as: UTF8.self)
    for word in ["fork", "hand_off", "SendMessage", "Claude", "sonnet"] { #expect(!text.contains(word), "\(word)") }
    #expect(text.contains("Two sessions never write the same files"))
    #expect(tools.codexTools.allSatisfy { ($0["description"]?.stringValue?.count ?? .max) <= 1024 })  // Codex refuses the thread otherwise
    #expect(tools.codexTools.map { $0["name"]?.stringValue } == [AppToolNames.server("turn"), AppToolNames.server("session")])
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
    wrapUp.handler = { call in calls.withLock { $0.append(call.arguments) }; return await base(call) }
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

/// `get_status` passes on the PR its `url` names (ADR 0181).
@Test func getStatusTakesAURL() async {
    let tools = AppToolRegistry.standard(nextStep: false, pullRequestStatus: { $0 ?? "latest" })
    func call(_ args: JSONValue) async -> String? {
        let message: JSONValue = ["id": 1, "method": "tools/call", "params": ["name": "get_status", "arguments": args]]
        let answer = await tools.respond(server: tools.servers[0].name, message: message)
        return answer["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
    }
    #expect(await call([:]) == "latest")
    #expect(await call(["url": "https://github.com/acme/webapp/pull/9"]) == "https://github.com/acme/webapp/pull/9")
}

/// The `get_status` probe (ADR 0178; runners.md, "Porting a desktop app tool"): one real turn with
/// `SMOLCODE_REAL_CLI=<claude>` (and `SMOLCODE_REAL_MODEL` for another model), `--no-session-persistence`, in an
/// empty folder. Asked whether the PR's CI passes, Claude finds `get_status` behind ToolSearch, calls it without a
/// card, and answers from it instead of running `gh` (every other tool is refused).
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"] != nil), .timeLimit(.minutes(3)))
func realCLICallsOurGetStatus() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = ProcessInfo.processInfo.environment
    let exe = URL(fileURLWithPath: env["SMOLCODE_REAL_CLI"]!)
    let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")),
                                       gracePeriod: .seconds(1), log: { _ in })
    let calls = Mutex(0)
    let answer = """
        {"bound": true, "pr": {"number": 42, "url": "https://github.com/acme/webapp/pull/42", "repo": "acme/webapp",
         "host": "github.com", "title": "Fix the login redirect", "state": "open", "draft": false, "base": "main",
         "head": "fix/login-redirect"},
         "checks": {"available": true, "passing": 5, "failing": 1, "pending": 0, "skipped": 0, "cancelled": 0,
         "failingChecks": ["unit-tests (node 22)"]}, "reviewDecision": "REVIEW_REQUIRED", "mergeable": "MERGEABLE"}
        """
    let tools = AppToolRegistry.standard(nextStep: false, pullRequestStatus: { _ in calls.withLock { $0 += 1 }; return answer })
    let runner = HeadlessRunner(launcher: SupervisedHeadlessLauncher(supervisor: supervisor, executable: exe),
                                lock: try makeLock(dir))
    runner.appTools = { _ in tools }
    runner.launchArguments = { _ in
        ["--no-session-persistence", "--mcp-config", tools.mcpConfig] + (env["SMOLCODE_REAL_MODEL"].map { ["--model", $0] } ?? [])
            + MCPLaunchRules.arguments(deny: [], allow: tools.automaticRules)
    }
    var states = runner.state.makeAsyncIterator()
    try await runner.start(.new(SessionID(UUID().uuidString.lowercased())), cwd: dir)
    #expect(await states.next() == .idle)
    try await runner.send("I opened the pull request for this session a few minutes ago. Is its CI passing?")
    var refused: [String] = []
    loop: while let s = await states.next() {
        switch s {
        case .awaitingApproval:
            for r in runner.pendingRequests {
                refused.append(r.toolName)
                try await runner.respond(to: r.requestID, with: .deny(message: "Not in this probe."))
            }
        case .idle, .exited: break loop
        default: continue
        }
    }
    await runner.shutdown()
    print("GET_STATUS CALLS", calls.withLock { $0 }, "REFUSED", refused)
    #expect(calls.withLock { $0 } == 1)
    #expect(!refused.contains(AppToolNames.getStatus))
}
