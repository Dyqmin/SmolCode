import AppCore
import Foundation
import Testing
@testable import Runners

/// `CodexRunner` against a scripted app-server (message shapes: codex-facts.md).
@MainActor
struct CodexRunnerTests {
    final class Launcher: CodexLaunching {
        let connection: InMemoryConnection
        init(_ connection: InMemoryConnection = InMemoryConnection()) { self.connection = connection }
        func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection { connection }
    }

    let connection: InMemoryConnection
    let runner: CodexRunner
    let seen = Seen()
    final class Seen { var events: [RunnerEvent] = []; var task: Task<Void, Never>? }

    init() {
        let launcher = Launcher()
        connection = launcher.connection
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        let lock = FileSessionLock(locksDirectory: dir, registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
        runner = CodexRunner(launcher: launcher, lock: lock, closeGrace: .milliseconds(50), stopGrace: .milliseconds(300))
        let seen = seen
        seen.task = runner.observe { seen.events.append($0) }
    }

    private func sent(_ method: String) -> [JSONValue] {
        connection.written.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }.filter { $0["method"]?.stringValue == method }
    }
    private func reply(to id: Int) -> JSONValue? {
        connection.written.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            .first { $0["method"] == nil && $0["id"] == .number(Double(id)) }
    }
    private func wait(_ what: String = "condition", _ done: () -> Bool) async throws {
        for _ in 0..<400 { if done() { return }; try await Task.sleep(for: .milliseconds(5)) }
        Issue.record("timed out: \(what)")
        throw CancellationError()
    }
    /// Answers the `n`th request of this method once it's written.
    private func answer(_ method: String, _ n: Int = 0, _ body: String) async throws {
        try await wait(method) { sent(method).count > n }
        connection.emit(#"{"id":\#(Int(sent(method)[n]["id"]!.doubleValue!)),\#(body)}"#)
    }
    private func start() async throws {
        let starting = Task { try await runner.start(.new(SessionID("s")), cwd: URL(fileURLWithPath: "/tmp")) }
        try await answer("initialize", 0, #""result":{}"#)
        try await answer("thread/start", 0, #""result":{"thread":{"id":"T","path":"/x/rollout-1-T.jsonl"}}"#)
        try await starting.value
    }
    private func note(_ method: String, _ params: String) { connection.emit(#"{"method":"\#(method)","params":{"threadId":"T",\#(params)}}"#) }
    private func startTurn() async throws {
        let sending = Task { try await runner.send("hi") }
        try await answer("turn/start", 0, #""result":{"turn":{"id":"U"}}"#)
        try await sending.value
    }

    @Test func startLearnsTheThreadAndAsksTheUserForApprovals() async throws {
        try await start()
        #expect(runner.threadID == "T")
        #expect(runner.transcript?.lastPathComponent == "rollout-1-T.jsonl")
        #expect(runner.currentState == .idle)
        try await startTurn()
        for request in [sent("thread/start")[0], sent("turn/start")[0]] {
            #expect(request["params"]?["approvalPolicy"] == "on-request")
            #expect(request["params"]?["approvalsReviewer"] == "user")
        }
        #expect(sent("turn/start")[0]["params"]?["sandboxPolicy"]?["networkAccess"] == false)
    }

    /// A rewind resumes the thread, then takes the turns away; it goes on in the file Codex names (ADR 0059).
    @Test func aRewindRevertsTheResumedThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        let lock = FileSessionLock(locksDirectory: dir, registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
        let runner = CodexRunner(launcher: Launcher(connection), lock: lock, threadID: "T", closeGrace: .milliseconds(50))
        let starting = Task { try await runner.start(.rewind(SessionID("s"), at: "U2"), cwd: URL(fileURLWithPath: "/tmp")) }
        try await answer("initialize", 0, #""result":{}"#)
        // A goal left active would start a turn at once (ADR 0226).
        try await answer("thread/goal/get", 0, #""result":{"goal":{"objective":"G","status":"active"}}"#)
        try await answer("thread/goal/set", 0, #""result":{}"#)
        #expect(sent("thread/goal/set")[0]["params"]?["status"] == "paused" && sent("thread/resume").isEmpty)
        try await answer("thread/resume", 0, #""result":{"thread":{"id":"T","path":"/x/rollout-1-T.jsonl"}}"#)
        try await answer("thread/revert", 0, #""result":{"thread":{"id":"T","path":"/x/rollout-2-T_F.jsonl"}}"#)
        try await starting.value
        #expect(sent("thread/revert")[0]["params"] == ["threadId": "T", "beforeTurnId": "U2"])
        #expect(runner.transcript?.lastPathComponent == "rollout-2-T_F.jsonl" && runner.nextLaunch == .resume(SessionID("s")))
    }

    /// A fork is made by its parent's thread and the last turn it keeps; from then on it's a thread of its own (ADR 0039).
    @Test func aForkStartsFromItsParentsThread() async throws {
        let starting = Task { try await runner.start(.fork(SessionID("s"), from: SessionID("P"), at: "U1"), cwd: URL(fileURLWithPath: "/tmp")) }
        try await answer("initialize", 0, #""result":{}"#)
        try await answer("thread/fork", 0, #""result":{"thread":{"id":"T","path":"/x/rollout-1-T.jsonl"}}"#)
        try await starting.value
        let params = sent("thread/fork")[0]["params"]
        #expect(params?["threadId"] == "P" && params?["lastTurnId"] == "U1" && params?["cwd"] == "/tmp" && params?["approvalsReviewer"] == "user")
        #expect(runner.threadID == "T" && runner.nextLaunch == .resume(SessionID("s")))
        try await startTurn()
        #expect(sent("turn/start")[0]["params"]?["threadId"] == "T")
    }

    /// Codex can't resume a thread nothing was said in. A fork's file is there at once, so that one it can.
    @Test(arguments: [false, true]) func onlyAThreadWithATurnOrAFileIsKept(isFork: Bool) async throws {
        let launch = isFork ? SessionLaunch.fork(SessionID("s"), from: SessionID("P"), at: nil) : .new(SessionID("s"))
        let starting = Task { try await runner.start(launch, cwd: URL(fileURLWithPath: "/tmp")) }
        try await answer("initialize", 0, #""result":{}"#)
        try await answer(isFork ? "thread/fork" : "thread/start", 0, #""result":{"thread":{"id":"T","path":"/x/rollout-1-T.jsonl"}}"#)
        try await starting.value
        await runner.shutdown()
        #expect(runner.threadID == (isFork ? "T" : nil) && (runner.transcript != nil) == isFork)
    }

    // MARK: Goals (ADR 0226)

    private func goal(_ status: String) { note("thread/goal/updated", #""turnId":null,"goal":{"objective":"G","status":"\#(status)"}"#) }
    private func goalTurn(_ id: String, ends status: String? = "completed", tool: Bool = true) {
        note("turn/started", #""turn":{"id":"\#(id)"}"#)
        if tool { note("item/started", #""item":{"type":"webSearch","id":"w\#(id)","query":"q"}"#) }
        if let status { note("turn/completed", #""turn":{"id":"\#(id)","status":"\#(status)"}"#) }
    }
    private var goalEvents: [GoalEvent] { seen.events.compactMap { if case .goal(let g) = $0 { g } else { nil } } }
    private var turnEnds: Int { seen.events.count { if case .turnEnded = $0 { true } else { false } } }
    private func pursue() async throws {
        try await start()
        let pursuing = Task { try await runner.pursue("G", resuming: false) }
        for method in ["thread/settings/update", "thread/goal/clear", "thread/goal/set"] { try await answer(method, 0, #""result":{}"#) }
        try await pursuing.value
        goal("active")
    }

    /// To the app a goal is one long turn, however many Codex makes of it.
    @Test func aGoalsTurnsAreOneToTheApp() async throws {
        try await pursue()
        #expect(sent("thread/goal/set")[0]["params"] == ["threadId": "T", "origin": "user", "objective": "G", "status": "active"])
        #expect(sent("thread/settings/update")[0]["params"]?["approvalsReviewer"] == "user")
        for n in 1...4 { goalTurn("U\(n)") }
        try await wait("turns") { goalEvents.count == 4 }
        #expect(runner.currentState == .running && turnEnds == 0)
        goalTurn("U5", ends: nil)
        goal("complete")
        note("turn/completed", #""turn":{"id":"U5","status":"completed"}"#)
        try await wait("met") { runner.currentState == .idle }
        try await wait("events") { goalEvents.last == .halted(.met) && turnEnds == 1 }
    }

    /// Codex tells how a resumed thread's goal stands right after it answers the resume, when the app may be starting it already.
    @Test func howAResumedGoalStoodDoesntEndIt() async throws {
        try await start()
        let pursuing = Task { try await runner.pursue("G", resuming: true) }
        try await wait("settings") { sent("thread/settings/update").count == 1 }
        goal("paused")
        try await answer("thread/settings/update", 0, #""result":{}"#)
        try await answer("thread/goal/set", 0, #""result":{"goal":{"objective":"G","status":"active"}}"#)
        goal("active")
        try await pursuing.value
        goalTurn("U1")
        try await wait("turn") { goalEvents.contains(.turn(note: nil)) }
        #expect(goalEvents == [.turn(note: nil)] && turnEnds == 0)
    }

    /// Codex leaves an interrupted goal active, and may have started the next turn already.
    @Test func stoppingPausesTheGoalAndCatchesALateTurn() async throws {
        try await pursue()
        goalTurn("U1", ends: nil)
        try await wait("turn") { goalEvents.count == 1 }
        try await runner.interrupt()
        try await wait("pause") { sent("thread/goal/set").count == 2 && sent("turn/interrupt").count == 1 }
        #expect(sent("thread/goal/set")[1]["params"]?["status"] == "paused")
        note("turn/completed", #""turn":{"id":"U1","status":"completed"}"#)  // it had just ended
        goalTurn("U2", ends: nil)
        try await wait("second interrupt") { sent("turn/interrupt").count == 2 }
        #expect(sent("turn/interrupt")[1]["params"]?["turnId"] == "U2")
        goal("active")  // the usage so far
        goal("paused")
        note("turn/completed", #""turn":{"id":"U2","status":"interrupted"}"#)
        try await wait("idle") { runner.currentState == .idle }
        try await wait("halted") { goalEvents.last == .halted(.stopped) }
        goal("paused")
        // An ordinary message after it is an ordinary turn.
        try await startTurn()
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait("reply") { runner.currentState == .idle }
        #expect(goalEvents.count { if case .halted = $0 { true } else { false } } == 1)
    }

    @Test func aPausedGoalsTurnFinishes() async throws {
        try await pursue()
        goalTurn("U1", ends: nil)
        try await wait("turn") { goalEvents.count == 1 }
        let halting = Task { try await runner.haltGoal() }
        try await answer("thread/goal/set", 1, #""result":{}"#)
        try await halting.value
        goal("paused")
        #expect(runner.currentState == .running && sent("turn/interrupt").isEmpty)
        note("turn/completed", #""turn":{"id":"U1","status":"completed"}"#)
        try await wait("idle") { runner.currentState == .idle && goalEvents.last == .halted(.stopped) }
    }

    @Test func turnsThatOnlyTalkPauseTheGoal() async throws {
        try await pursue()
        for n in 1...3 { goalTurn("U\(n)", tool: false) }
        try await wait("pause") { sent("thread/goal/set").count == 2 }
        goal("paused")
        try await wait("halted") { goalEvents.last == .halted(.noProgress) }
        #expect(runner.currentState == .idle)
    }

    @Test(arguments: [("usageLimited", GoalEnd.usageLimit), ("blocked", .failed("boom"))])
    func aFailedTurnHaltsTheGoal(status: String, end: GoalEnd) async throws {
        try await pursue()
        goalTurn("U1", ends: nil)
        goal(status)
        note("turn/completed", #""turn":{"id":"U1","status":"failed","error":{"message":"boom"}}"#)
        try await wait("halted") { goalEvents.last == .halted(end) }
        try await wait("idle") { runner.currentState == .idle }
    }

    /// Refusing an approval with "cancel" interrupts the turn, and Codex keeps the goal active.
    @Test func aTurnInterruptedElsewherePausesTheGoalToo() async throws {
        try await pursue()
        goalTurn("U1", ends: "interrupted")
        try await wait("pause") { sent("thread/goal/set").count == 2 && goalEvents.last == .halted(.stopped) }
        goal("active")
        goal("paused")
        try await Task.sleep(for: .milliseconds(30))
        #expect(runner.currentState == .idle && goalEvents.count == 2)
    }

    /// Asked for in words, the agent sets itself a goal.
    @Test func aGoalTheAgentSetIsTakenOver() async throws {
        try await start()
        try await startTurn()
        goal("active")
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        goalTurn("U2")
        try await wait("adopted") { goalEvents == [.adopted("G"), .turn(note: nil)] }
        #expect(runner.currentState == .running)
    }

    /// Cleared in the middle of a turn, the goal is over when that turn is.
    @Test func aGoalClearedDuringItsTurnEndsWithIt() async throws {
        try await pursue()
        goalTurn("U1", ends: nil)
        note("thread/goal/cleared", #""x":0"#)
        try await wait("turn") { goalEvents.count == 1 }
        #expect(runner.currentState == .running)
        note("turn/completed", #""turn":{"id":"U1","status":"completed"}"#)
        try await wait("halted") { goalEvents.last == .halted(.stopped) && turnEnds == 1 && runner.currentState == .idle }
        #expect(sent("thread/goal/set").count == 1)  // nothing left to pause
    }

    @Test func aGoalCodexDoesntGoOnWithIsPausedAndOver() async throws {
        try await pursue()
        goalTurn("U1")
        try await wait("halted") { goalEvents.last == .halted(.failed("Codex didn't go on with it")) }
        try await wait("pause") { sent("thread/goal/set").count == 2 && turnEnds == 1 }
        #expect(sent("thread/goal/set")[1]["params"]?["status"] == "paused")
        #expect(runner.currentState == .idle)
    }

    @Test func aTurnStreamsAndEnds() async throws {
        try await start(); try await startTurn()
        note("item/started", #""item":{"type":"agentMessage","id":"m","text":""}"#)
        note("item/agentMessage/delta", #""itemId":"m","delta":"Hel""#)
        note("item/completed", #""item":{"type":"agentMessage","id":"m","text":"Hello"}"#)
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runner.currentState == .idle && seen.events.count == 8 }
        #expect(Array(seen.events.prefix(6)) == [
            .reply(id: "m", .blockStarted(0, kind: "text")), .reply(id: "m", .text(0, "Hel")), .reply(id: "m", .text(0, "lo")),
            .reply(id: "m", .blockEnded(0)), .reply(id: "m", .ended), .transcriptWritten])
    }

    @Test func aCommandApprovalIsAnsweredAndDenyLetsTheTurnGoOn() async throws {
        try await start(); try await startTurn()
        connection.emit(#"{"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"T","itemId":"c","command":"/bin/zsh -lc 'touch x'","reason":"Why","availableDecisions":["accept","cancel"]}}"#)
        try await wait { runner.currentState == .awaitingApproval && !seen.events.isEmpty }
        guard case .request(let request)? = seen.events.last else { Issue.record("no request"); return }
        #expect(request.input == ["command": "touch x"])
        #expect(request.description == "Why")
        #expect(request.permissionSuggestions.isEmpty)
        try await runner.respond(to: request.requestID, with: .deny(message: ""))
        #expect(reply(to: 7)?["result"]?["decision"] == "decline")
        #expect(runner.currentState == .running)
    }

    static let mcpAsk = #""params":{"threadId":"T","serverName":"notes","mode":"form","message":"Allow?","requestedSchema":{"type":"object","properties":{}},"_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"],"tool_name":"add","tool_params":{"text":"a"}}}"#

    @Test func anMCPCallAsksAndTakesEachAnswer() async throws {
        try await start(); try await startTurn()
        for id in [1, 2, 3] { connection.emit(#"{"id":\#(id),"method":"mcpServer/elicitation/request",\#(Self.mcpAsk)}"#) }
        try await wait { seen.events.count == 3 }
        let asked = seen.events.compactMap { if case .request(let r) = $0 { r } else { nil } }
        guard asked.count == 3 else { Issue.record("not asked: \(seen.events)"); return }
        #expect(asked[0].toolName == "mcp__notes__add" && asked[0].displayName == "add")
        #expect(asked[0].input == ["text": "a"])
        try await runner.respond(to: asked[0].requestID, with: .allow(asked[0]))
        try await runner.respond(to: asked[1].requestID, with: .allow(asked[1], rememberingFor: "session"))
        try await runner.respond(to: asked[2].requestID, with: .deny(message: ""))
        #expect(reply(to: 1)?["result"] == ["action": "accept", "content": .object([:]), "_meta": .null])
        #expect(reply(to: 2)?["result"] == ["action": "accept", "content": .object([:]), "_meta": ["persist": "session"]])
        #expect(reply(to: 3)?["result"] == ["action": "decline", "content": .null, "_meta": .null])
        #expect(runner.currentState == .running)
    }

    private func asked(_ id: Int, _ method: String, _ params: String) async throws -> ToolPermissionRequest {
        let before = seen.events.count
        connection.emit(#"{"id":\#(id),"method":"\#(method)","params":{"threadId":"T",\#(params)}}"#)
        try await wait(method) { seen.events.count > before }
        guard case .request(let request)? = seen.events.last else { throw CancellationError() }
        return request
    }

    @Test func alwaysAllowingAnMCPToolIsLeftToCodexsConfig() async throws {
        try await start(); try await startTurn()
        connection.emit(#"{"id":1,"method":"mcpServer/elicitation/request",\#(Self.mcpAsk)}"#)
        try await wait { !seen.events.isEmpty }
        guard case .request(let request)? = seen.events.last else { Issue.record("not asked"); return }
        try await runner.respond(to: request.requestID, with: .allow(request, rememberingFor: "userSettings"))
        #expect(reply(to: 1)?["result"]?["_meta"] == ["persist": "always"])
    }

    /// Input the card can't give, and an approval of an unknown kind, aren't answered with a yes.
    @Test func anElicitationTheCardCantShowIsCancelled() async throws {
        try await start(); try await startTurn()
        for (id, rest) in [(4, #""mode":"form","message":"?","requestedSchema":{"type":"object","properties":{"o":{"type":"object"}}},"_meta":null"#),
                           (5, #""mode":"form","message":"?","requestedSchema":{"type":"object","properties":{}},"_meta":{"codex_approval_kind":"new"}"#),
                           (6, #""mode":"url","message":"?","url":"file:///etc/hosts","elicitationId":"e","_meta":null"#)] {
            connection.emit(#"{"id":\#(id),"method":"mcpServer/elicitation/request","params":{"threadId":"T","serverName":"notes",\#(rest)}}"#)
            try await wait { reply(to: id) != nil }
            #expect(reply(to: id)?["result"]?["action"] == "cancel")
        }
        #expect(runner.currentState == .running)
    }

    @Test func anMCPFormIsAnsweredWithItsValues() async throws {
        try await start(); try await startTurn()
        let schema = #"{"type":"object","required":["name","level"],"properties":{"count":{"type":"integer","minimum":1,"maximum":9,"default":3},"draft":{"type":"boolean"},"level":{"type":"string","oneOf":[{"const":"l","title":"Low"}]},"name":{"type":"string","minLength":2},"tags":{"type":"array","items":{"type":"string","enum":["a","b"]}}}}"#
        let request = try await asked(4, "mcpServer/elicitation/request", #""serverName":"notes","mode":"form","message":"Details?","requestedSchema":\#(schema),"_meta":null"#)
        let form = try #require(request.form)
        #expect(form.server == "notes" && form.message == "Details?")
        #expect(form.fields.map(\.id) == ["name", "level", "count", "draft", "tags"])
        #expect(form.fields[1].kind == .choice([.init(value: "l", title: "Low")]))
        #expect(form.fields[2].initial == 3 && form.fields[3].initial == false)
        #expect(!form.fields[0].accepts("a") && form.fields[0].accepts("ab") && !form.fields[0].accepts(nil))
        #expect(!form.fields[2].accepts(.number(1.5)) && !form.fields[2].accepts(10) && form.fields[2].accepts(nil))
        let values: JSONValue = ["name": "ab", "level": "l"]
        try await runner.respond(to: request.requestID, with: .allow(updatedInput: values))
        #expect(reply(to: 4)?["result"] == ["action": "accept", "content": values, "_meta": .null])
    }

    /// Also outside a turn: the Session is idle again after the answer.
    @Test func anMCPLinkIsAccepted() async throws {
        try await start()
        let request = try await asked(4, "mcpServer/elicitation/request", #""serverName":"notes","mode":"url","message":"Sign in","url":"https://example.com/a","elicitationId":"e","_meta":null"#)
        #expect(request.form?.url?.absoluteString == "https://example.com/a")
        #expect(runner.currentState == .awaitingApproval)
        try await runner.respond(to: request.requestID, with: .allow(request))
        #expect(reply(to: 4)?["result"] == ["action": "accept", "content": .null, "_meta": .null])
        #expect(runner.currentState == .idle)
    }

    @Test func moreAccessIsShownAndGrantedAsAsked() async throws {
        try await start(); try await startTurn()
        let params = #""reason":"Why","permissions":{"network":{"enabled":true},"fileSystem":{"read":null,"write":["/a"],"entries":[{"path":{"type":"path","path":"/a"},"access":"write"},{"path":{"type":"special","value":"x"},"access":"read"}]}}"#
        for (id, scope) in [(1, "turn"), (2, "session"), (3, "")] {
            let request = try await asked(id, "item/permissions/requestApproval", params)
            #expect(request.access.count == 3 && request.access[0] == "Write to /a" && request.access[1].contains("special") && request.access[2] == "Use the network")
            let decision: PermissionDecision = switch scope {
            case "turn": .allow(request)
            case "session": .allow(request, rememberingFor: "session")
            default: .deny(message: "")
            }
            try await runner.respond(to: request.requestID, with: decision)
            let result = reply(to: id)?["result"]
            #expect(result?["permissions"] == (scope.isEmpty ? .object([:]) : request.input))
            #expect(result?["scope"]?.stringValue == (scope.isEmpty ? "turn" : scope))
        }
    }

    @Test func aBlockingQuestionIsAnsweredByItsID() async throws {
        try await start(); try await startTurn()
        let request = try await asked(4, "item/tool/requestUserInput", #""questions":[{"id":"c","question":"Color?","options":[{"label":"Red"}]},{"id":"s","question":"Size?","options":null}]"#)
        #expect(request.isQuestion)
        try await runner.respond(to: request.requestID, with: .answer(request, answers: ["Color?": "Red"]))
        #expect(reply(to: 4)?["result"] == ["answers": ["c": ["answers": ["Red"]]]])
    }

    /// The current models ask in a message and don't wait for a result: nothing to answer on the wire, so no approval either.
    @Test func aQuestionInAMessageIsReported() async throws {
        try await start(); try await startTurn()
        note("item/completed", #""item":{"type":"agentMessage","id":"m","text":"Color?\n- Red","delivery":"async","questions":[{"title":"Color?","options":["Red"]},{"title":"Size?","options":["S"]}]}"#)
        try await wait { seen.events.last == .transcriptWritten }
        let questions = seen.events.compactMap { if case .question(let q) = $0 { q } else { nil } }
        let question = try #require(questions.first)
        #expect(question.isQuestion && runner.currentState == .running)
        #expect(question.answerMessage(.answer(question, answers: ["Color?": "Red", "Size?": "S"])) == "Color?\nRed\n\nSize?\nS")
        #expect(question.answerMessage(.allow(question)) == nil)
    }

    @Test func eachTurnRunsWithTheSettingsOfTheMoment() async throws {
        runner.turnSettings = { CodexTurnSettings(mode: .bypass, model: "m1", effort: "high") }
        try await start(); try await startTurn()
        #expect(sent("thread/start")[0]["params"]?["sandbox"] == "danger-full-access")
        let first = sent("turn/start")[0]["params"]
        #expect(first?["approvalPolicy"] == "never" && first?["sandboxPolicy"] == ["type": "dangerFullAccess"])
        #expect(first?["model"] == "m1" && first?["effort"] == "high")
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runner.currentState == .idle }
        runner.turnSettings = { CodexTurnSettings(mode: .auto) }
        let second = Task { try await runner.send("more") }
        try await answer("turn/start", 1, #""result":{"turn":{"id":"V"}}"#)
        try await second.value
        let next = sent("turn/start")[1]["params"]
        #expect(next?["approvalPolicy"] == "on-request" && next?["approvalsReviewer"] == "auto_review")
        #expect(next?["sandboxPolicy"]?["type"] == "workspaceWrite" && next?["model"] == nil)
    }

    @Test func imagesGoWithTheMessage() async throws {
        try await start()
        let sending = Task { try await runner.send("look", images: [PromptImage(mediaType: "image/png", data: Data([1, 2, 3]))]) }
        try await answer("turn/start", 0, #""result":{"turn":{"id":"U"}}"#)
        try await sending.value
        let input = sent("turn/start")[0]["params"]?["input"]?.arrayValue
        #expect(input?.first == ["type": "image", "url": "data:image/png;base64,AQID"])
        #expect(input?.last?["text"] == "look")
    }

    @Test func theCatalogListsModelsAndTheConfigsPick() async throws {
        try await start()
        let reading = Task { try await runner.catalog() }
        try await answer("model/list", 0, #""result":{"data":[{"model":"m1","displayName":"M 1","description":"Good","hidden":false,"isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"low","description":"Quick"}],"defaultReasoningEffort":"low"},{"model":"h","hidden":true}],"nextCursor":"n"}"#)
        try await answer("model/list", 1, #""result":{"data":[{"model":"m2","displayName":"M 2"}],"nextCursor":null}"#)
        try await answer("config/read", 0, #""result":{"config":{"model":"m2","model_reasoning_effort":"high"}}"#)
        let catalog = try await reading.value
        #expect(catalog.models.map(\.id) == ["m1", "m2"])
        #expect(catalog.models[0].efforts == [.init(id: "low", summary: "Quick")])
        #expect(catalog.configModel == "m2" && catalog.configEffort == "high")
    }

    @Test func aFileApprovalShowsThePatchFromItsItem() async throws {
        try await start(); try await startTurn()
        note("item/started", #""item":{"type":"fileChange","id":"f","changes":[{"path":"/r/a","kind":{"type":"add"},"diff":"one\n"}]}"#)
        connection.emit(#"{"id":"q","method":"item/fileChange/requestApproval","params":{"threadId":"T","itemId":"f"}}"#)
        try await wait { runner.currentState == .awaitingApproval }
        try await wait { if case .request? = seen.events.last { true } else { false } }
        guard case .request(let request)? = seen.events.last else { return }
        #expect(request.toolName == "Write")
        #expect(request.input == ["file_path": "/r/a", "content": "one\n"])
    }

    /// What a command asks beyond itself is told, and it's remembered only where Codex offers that.
    @Test func aCommandApprovalSaysWhatElseItAsksAndIsRemembered() async throws {
        try await start(); try await startTurn()
        let request = try await asked(1, "item/commandExecution/requestApproval", #""itemId":"c","command":"curl x","reason":"Why","networkApprovalContext":{"host":"x.com"},"additionalPermissions":{"network":true},"availableDecisions":["accept","acceptForSession"]"#)
        #expect(request.description == #"Why Connects to x.com. Also asks for: {"network":true}"#)
        #expect(request.permissionSuggestions.count == 1)
        try await runner.respond(to: request.requestID, with: .allow(request, rememberingFor: "session"))
        #expect(reply(to: 1)?["result"]?["decision"] == "acceptForSession")
        let plain = try await asked(2, "item/commandExecution/requestApproval", #""itemId":"d","command":"ls","additionalPermissions":null"#)
        #expect(plain.description == nil && plain.permissionSuggestions.isEmpty)
        try await runner.respond(to: plain.requestID, with: .allow(plain))
        #expect(reply(to: 2)?["result"]?["decision"] == "accept")
    }

    @Test func aFileApprovalShowsEveryFileAndTheFolderItOpens() async throws {
        try await start(); try await startTurn()
        note("item/started", #""item":{"type":"fileChange","id":"f","changes":[{"path":"/r/b","kind":{"type":"add"},"diff":"two\n"},{"path":"/r/a","kind":{"type":"add"},"diff":"one\n"}]}"#)
        try await wait { seen.events.contains { if case .toolCalls = $0 { true } else { false } } }
        let request = try await asked(1, "item/fileChange/requestApproval", #""itemId":"f","grantRoot":"/r""#)
        #expect(request.toolName == "Edit files")
        #expect(request.input == ["files": [["file_path": "/r/a", "content": "one\n"], ["file_path": "/r/b", "content": "two\n"]]])
        #expect(request.access == ["Write to /r for the rest of the Session"])
        note("item/started", #""item":{"type":"fileChange","id":"one","changes":[{"path":"/r/c","kind":{"type":"add"},"diff":"c\n"}]}"#)
        try await wait { seen.events.count { if case .toolCalls = $0 { true } else { false } } == 2 }
        let single = try await asked(3, "item/fileChange/requestApproval", #""itemId":"one","grantRoot":"/r""#)
        #expect(single.toolName == "Write" && single.access == ["Write to /r for the rest of the Session"])
        // A patch that was never told still asks.
        let unknown = try await asked(2, "item/fileChange/requestApproval", #""itemId":"g""#)
        #expect(unknown.toolName == "Edit files" && unknown.input == ["files": []] && unknown.access.isEmpty)
    }

    /// Answered elsewhere, or the turn is over: the card must go.
    @Test func approvalsAreWithdrawn() async throws {
        try await start(); try await startTurn()
        for id in [1, 2] {
            connection.emit(#"{"id":\#(id),"method":"item/commandExecution/requestApproval","params":{"threadId":"T","itemId":"c","command":"x"}}"#)
        }
        note("serverRequest/resolved", #""requestId":1"#)
        try await wait { seen.events.contains(.requestWithdrawn(id: "codex-1")) }
        #expect(runner.currentState == .awaitingApproval)
        note("turn/completed", #""turn":{"id":"U","status":"interrupted"}"#)
        try await wait { seen.events.contains(.requestWithdrawn(id: "codex-2")) && runner.currentState == .idle }
    }

    // MARK: App tools (ADR 0142)

    private func call(_ id: Int, thread: String = "T", namespace: String = AppToolNames.server("turn"), tool: String) {
        connection.emit(#"{"id":\#(id),"method":"item/tool/call","params":{"threadId":"\#(thread)","turnId":"U","callId":"call-\#(id)","namespace":"\#(namespace)","tool":"\#(tool)","arguments":{"recap":"Done.","ask":"More?"}}}"#)
    }
    private func resultText(_ id: Int) -> String? { reply(to: id)?["result"]?["contentItems"]?.arrayValue?.first?["text"]?.stringValue }

    @Test func appToolsAreOfferedAndAnswered() async throws {
        runner.appTools = { .standard(nextStep: true) }
        try await start(); try await startTurn()
        let offered = sent("thread/start")[0]["params"]?["dynamicTools"]?.arrayValue
        #expect(offered?.count == 1 && offered?.first?["name"] == .string(AppToolNames.server("turn")))
        #expect(offered?.first?["tools"]?.arrayValue?.first?["name"] == "wrap_up")
        call(1, tool: "wrap_up")
        call(2, thread: "CHILD", tool: "wrap_up")
        call(3, tool: "gone")
        try await wait { (1...3).allSatisfy { reply(to: $0) != nil } }
        #expect(reply(to: 1)?["result"]?["success"] == true)
        #expect(resultText(1)?.hasPrefix("Shown in the Next step card") == true)
        #expect(reply(to: 2)?["result"]?["success"] == false && resultText(2)?.contains("subagents") == true)
        #expect(reply(to: 3)?["result"]?["success"] == false)
        #expect(!seen.events.contains { if case .failed = $0 { true } else { false } })
    }

    @Test func withoutAppToolsNoneAreOffered() async throws {
        try await start()
        #expect(sent("thread/start")[0]["params"]?["dynamicTools"] == nil)
    }

    /// A tool can wait for the user: it hears when Codex gives up on the call, and a late answer isn't sent.
    @Test func aStoppedCallIsCancelled() async throws {
        final class Flag: @unchecked Sendable { var cancelled = false }
        let flag = Flag()
        let waiting = AppTool(name: "wait", description: "", inputSchema: ["type": "object"], approval: .automatic) { _ in
            try? await Task.sleep(for: .seconds(60))
            flag.cancelled = Task.isCancelled
            return ("late", false)
        }
        runner.appTools = { AppToolRegistry(servers: [AppToolServer(group: "turn", tools: [waiting])]) }
        try await start(); try await startTurn()
        call(1, tool: "wait")
        try await Task.sleep(for: .milliseconds(30))
        note("item/completed", #""item":{"type":"dynamicToolCall","id":"call-1","tool":"wait","status":"failed","success":false}"#)
        try await wait { flag.cancelled }
        #expect(reply(to: 1) == nil)
    }

    @Test func anUnknownRequestIsRefusedNotIgnored() async throws {
        try await start(); try await startTurn()
        connection.emit(#"{"id":9,"method":"something/new","params":{"threadId":"T"}}"#)
        try await wait { reply(to: 9) != nil }
        #expect(reply(to: 9)?["error"]?["code"] == .number(-32601))
    }

    /// Codex leaves commands and subagents running on an interrupt.
    @Test func stopReachesCommandsAndSubagents() async throws {
        try await start(); try await startTurn()
        note("item/started", #""item":{"type":"commandExecution","id":"c","processId":"42","command":"sleep 60","commandActions":[]}"#)
        connection.emit(#"{"method":"turn/started","params":{"threadId":"CHILD","turn":{"id":"CU"}}}"#)
        connection.emit(#"{"method":"item/started","params":{"threadId":"CHILD","item":{"type":"commandExecution","id":"cc","processId":"43","command":"sleep 60","commandActions":[]}}}"#)
        try await wait { seen.events.count == 2 }
        try await Task.sleep(for: .milliseconds(20))
        try await runner.interrupt()
        try await wait { sent("turn/interrupt").count == 2 && sent("thread/backgroundTerminals/terminate").count == 2 }
        #expect(Set(sent("turn/interrupt").compactMap { $0["params"]?["turnId"]?.stringValue }) == ["U", "CU"])
        #expect(Set(sent("thread/backgroundTerminals/terminate").compactMap { $0["params"]?["processId"]?.stringValue }) == ["42", "43"])
        #expect(Set(sent("thread/backgroundTerminals/terminate").compactMap { $0["params"]?["threadId"]?.stringValue }) == ["T", "CHILD"])
        note("turn/completed", #""turn":{"id":"U","status":"interrupted"}"#)
        try await wait { runner.currentState == .idle }
        #expect(runner.isProcessRunning)
    }

    private func command(_ event: String, _ id: String, thread: String = "T", _ more: String = "") {
        connection.emit(#"{"method":"item/\#(event)","params":{"threadId":"\#(thread)","item":{"type":"commandExecution","id":"\#(id)","processId":"p-\#(id)","command":"/bin/zsh -lc 'npm run \#(id)'"\#(more)}}}"#)
    }
    /// What was last said to run on, by ID.
    private var runningOn: [RunningCommand] {
        seen.events.reversed().lazy.compactMap { if case .runningCommands(let list) = $0 { list } else { nil } }.first ?? []
    }

    /// A command that outlives its turn is shown, and only its own Stop ends it (ADR 0225).
    @Test func aCommandLeftRunningIsShownAndStoppedByItself() async throws {
        try await start(); try await startTurn()
        note("turn/started", #""turn":{"id":"U"}"#)
        command("started", "server")
        command("started", "quick")
        command("completed", "quick", #","exitCode":0"#)
        note("item/commandExecution/outputDelta", #""itemId":"server","delta":"ready\n""#)
        try await wait { runner.commandOutput("server") == "ready\n" }
        #expect(!runner.hasRunningCommands && runningOn.isEmpty)
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runningOn.map(\.command) == ["npm run server"] }
        #expect(runner.hasRunningCommands && runner.currentState == .idle)

        // A later turn's stop takes its own command only.
        let sending = Task { try await runner.send("more") }
        try await answer("turn/start", 1, #""result":{"turn":{"id":"V"}}"#)
        try await sending.value
        command("started", "build")
        note("item/commandExecution/outputDelta", #""itemId":"build","delta":"x""#)
        try await wait { runner.commandOutput("build") == "x" }
        try await runner.interrupt()
        func stopped() -> [String] { sent("thread/backgroundTerminals/terminate").compactMap { $0["params"]?["processId"]?.stringValue } }
        try await wait { stopped() == ["p-build"] }
        note("turn/completed", #""turn":{"id":"V","status":"interrupted"}"#)
        command("completed", "build", #","exitCode":-1"#)
        try await wait { runner.currentState == .idle }
        #expect(!stopped().contains("p-server") && runningOn.map(\.id) == ["server"])

        let stopping = Task { try await runner.stopCommand("server") }
        try await wait { runningOn.first?.isStopping == true && stopped().last == "p-server" }
        let n = sent("thread/backgroundTerminals/terminate").count - 1
        try await answer("thread/backgroundTerminals/terminate", n, #""result":{"terminated":true}"#)
        try await stopping.value
        #expect(runningOn.count == 1)  // until Codex says it's over
        command("completed", "server", #","exitCode":-1"#)
        try await wait { runningOn.isEmpty && !runner.hasRunningCommands }
        let ends = seen.events.filter { if case .commandEnded = $0 { true } else { false } }
        #expect(ends == [.commandEnded(id: "server", .stoppedByUser)])
    }

    @Test func aSubagentsCommandIsStoppedInItsThreadAndEndsWithTheProcess() async throws {
        try await start(); try await startTurn()
        connection.emit(#"{"method":"turn/started","params":{"threadId":"CHILD","turn":{"id":"CU"}}}"#)
        command("started", "a", thread: "CHILD")
        command("started", "b", thread: "CHILD")
        command("started", "c", thread: "CHILD")
        connection.emit(#"{"method":"turn/completed","params":{"threadId":"CHILD","turn":{"id":"CU","status":"completed"}}}"#)
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runningOn.count == 3 && runningOn.allSatisfy(\.bySubagent) }
        command("completed", "a", thread: "CHILD", #","exitCode":3"#)
        try await wait { seen.events.contains(.commandEnded(id: "a", .exited(3))) }
        // One Codex doesn't have any more goes, as its end won't come.
        let stopping = Task { try await runner.stopCommand("b") }
        try await answer("thread/backgroundTerminals/terminate", 0, #""result":{"terminated":false}"#)
        try await stopping.value
        #expect(sent("thread/backgroundTerminals/terminate")[0]["params"]?["threadId"] == "CHILD")
        try await wait { runningOn.map(\.id) == ["c"] }
        await runner.shutdown()
        try await wait { runningOn.isEmpty && seen.events.contains(.commandEnded(id: "c", .processEnded)) }
    }

    @Test func aLongOutputKeepsItsEnd() async throws {
        try await start(); try await startTurn()
        command("started", "a")
        for text in [String(repeating: "x", count: 32_000), "end"] { note("item/commandExecution/outputDelta", #""itemId":"a","delta":"\#(text)""#) }
        try await wait { runner.commandOutput("a").hasSuffix("end") }
        #expect(runner.commandOutput("a").count == 16_000)
    }

    @Test func aStopThatFailsLeavesTheCommandRunning() async throws {
        try await start(); try await startTurn()
        command("started", "a")
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runningOn.count == 1 }
        let stopping = Task { try await runner.stopCommand("a") }
        try await answer("thread/backgroundTerminals/terminate", 0, #""error":{"code":1,"message":"no"}"#)
        await #expect(throws: CodexError.self) { try await stopping.value }
        try await wait { runningOn.first?.isStopping == false }
        #expect(runner.hasRunningCommands)
    }

    @Test func aStopBeforeTheTurnHasAnIDWaitsForIt() async throws {
        try await start()
        let sending = Task { try await runner.send("hi") }
        try await wait { sent("turn/start").count == 1 }
        try await runner.interrupt()
        #expect(sent("turn/interrupt").isEmpty)
        try await answer("turn/start", 0, #""result":{"turn":{"id":"U"}}"#)
        try await sending.value
        try await wait { sent("turn/interrupt").count == 1 }
    }

    @Test func aTurnThatIgnoresStopEndsWithItsProcess() async throws {
        try await start(); try await startTurn()
        try await runner.interrupt()
        try await wait { !runner.isProcessRunning }
        #expect(seen.events.contains { if case .failed = $0 { true } else { false } })
    }

    @Test func aTurnThatEndsBeforeItsAnswerStaysEnded() async throws {
        try await start()
        let sending = Task { try await runner.send("hi") }
        try await wait { sent("turn/start").count == 1 }
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        try await wait { runner.currentState == .idle }
        try await answer("turn/start", 0, #""result":{"turn":{"id":"U"}}"#)
        try await sending.value
        #expect(runner.currentState == .idle)
    }

    @Test func aMessageDuringATurnSteersItOrStartsTheNext() async throws {
        try await start(); try await startTurn()
        let second = Task { try await runner.send("more") }
        try await answer("turn/steer", 0, #""error":{"code":-32600,"message":"no active turn to steer"}"#)
        try await answer("turn/start", 1, #""result":{"turn":{"id":"V"}}"#)
        try await second.value
        #expect(sent("turn/steer")[0]["params"]?["expectedTurnId"] == "U")
    }

    @Test func aRetriedErrorIsQuietAndAFailedTurnSaysWhy() async throws {
        try await start(); try await startTurn()
        note("error", #""turnId":"U","willRetry":true,"error":{"message":"reconnecting"}"#)
        note("turn/completed", #""turn":{"id":"U","status":"failed","error":{"message":"limit reached"}}"#)
        try await wait { runner.currentState == .idle }
        try await wait { seen.events.contains(.failed("Codex: limit reached")) }
        #expect(seen.events.count { if case .failed = $0 { true } else { false } } == 1)
    }

    @Test func aThreadOpenElsewhereDoesNotStart() async throws {
        let starting = Task { try await runner.start(.new(SessionID("s")), cwd: URL(fileURLWithPath: "/tmp")) }
        try await answer("initialize", 0, #""result":{}"#)
        try await answer("thread/start", 0, #""error":{"code":1,"message":"thread T already has an active writer"}"#)
        await #expect(throws: CodexError.self) { try await starting.value }
        #expect(!runner.isProcessRunning)
    }

    /// The path goes along, so of two skills with one name Codex takes the one picked; the first word only.
    @Test func aSkillGoesWithItsFile() async throws {
        try await start()
        runner.skillFile = { $0 == "greet" ? URL(fileURLWithPath: "/s/greet/SKILL.md") : nil }
        for (n, prompt) in ["$greet Ada", "$HOME is unset", "say $greet"].enumerated() {
            let sending = Task { try await runner.send(prompt) }
            try await answer("turn/start", n, #""result":{"turn":{"id":"U\#(n)"}}"#)
            try await sending.value
            note("turn/completed", #""turn":{"id":"U\#(n)","status":"completed"}"#)
            try await wait { runner.currentState == .idle }
        }
        let inputs = sent("turn/start").map { $0["params"]?["input"]?.arrayValue ?? [] }
        #expect(inputs.map(\.count) == [2, 1, 1])
        #expect(inputs[0][1] == ["type": "skill", "name": "greet", "path": "/s/greet/SKILL.md"])
    }

    @Test func skillsAreListedWithoutTheOnesTurnedOff() async throws {
        try await start()
        var changes = 0
        runner.skillsChanged = { changes += 1 }
        connection.emit(#"{"method":"skills/changed","params":{}}"#)
        let listing = Task { try await runner.skills(in: URL(fileURLWithPath: "/r")) }
        try await answer("skills/list", 0, #""result":{"data":[{"cwd":"/r","errors":[],"skills":[{"name":"a","description":"Long","interface":{"shortDescription":"Short"},"path":"/r/a/SKILL.md","scope":"repo","enabled":true,"pluginId":null},{"name":"off","description":"","path":"/r/off/SKILL.md","scope":"user","enabled":false,"pluginId":null},{"name":"p:b","description":"B","path":"/p/b/SKILL.md","scope":"user","enabled":true,"pluginId":"p"}]}]}"#)
        let skills = try await listing.value
        #expect(skills.map(\.name) == ["a", "p:b"] && skills.map(\.summary) == ["Short", "B"])
        #expect(skills.map(\.scope) == [.repo, .user] && skills.map(\.isPlugins) == [false, true] && changes == 1)
    }

    /// It takes no messages: one sent meanwhile starts the next turn.
    @Test func compactingIsATurnAMessageWaitsFor() async throws {
        try await start()
        let compacting = Task { try await runner.perform(.compact, instructions: "", target: nil) }
        try await answer("thread/compact/start", 0, #""result":{}"#)
        try await compacting.value
        #expect(runner.currentState == .running)
        note("turn/started", #""turn":{"id":"K"}"#)
        let sending = Task { try await runner.send("next") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sent("turn/steer").isEmpty && sent("turn/start").isEmpty)
        note("turn/completed", #""turn":{"id":"K","status":"completed"}"#)
        try await answer("turn/start", 0, #""result":{"turn":{"id":"U"}}"#)
        try await sending.value
        #expect(runner.currentState == .running)
        // During a turn Codex would stop it for a compaction, so none is started.
        await #expect(throws: CodexError.self) { try await runner.perform(.compact, instructions: "", target: nil) }
        #expect(sent("thread/compact/start").count == 1)
    }

    private func startReview(_ instructions: String = "", target: ReviewTarget? = nil) async throws {
        try await start()
        let reviewing = Task { try await runner.perform(.review, instructions: instructions, target: target) }
        try await answer("review/start", 0, #""result":{"turn":{"id":"R"},"reviewThreadId":"T"}"#)
        try await reviewing.value
    }

    @Test(arguments: [(ReviewTarget.against("origin/main"), ["type": "baseBranch", "branch": "origin/main"] as JSONValue),
                      (ReviewTarget.commit("03201aa"), ["type": "commit", "sha": "03201aa"] as JSONValue)])
    func aReviewOfARefNamesIt(target: ReviewTarget, sent expected: JSONValue) async throws {
        try await startReview("the words", target: target)
        #expect(sent("review/start")[0]["params"]?["target"] == expected)
    }

    /// `turn/started` names the reviewer's turn, `turn/completed` the review's (codex-facts.md).
    @Test func aReviewEndsWithItsOwnTurn() async throws {
        try await startReview()
        #expect(sent("review/start")[0]["params"]?["target"] == ["type": "uncommittedChanges"])
        note("turn/started", #""turn":{"id":"inner"}"#)
        note("item/started", #""item":{"type":"enteredReviewMode","id":"e","review":"current changes"}"#)
        note("item/completed", #""item":{"type":"exitedReviewMode","id":"x","review":"Fine."}"#)
        note("item/completed", #""item":{"type":"agentMessage","id":"m","text":"Fine."}"#)
        note("turn/completed", #""turn":{"id":"R","status":"completed"}"#)
        try await wait { runner.currentState == .idle && seen.events.contains(.turnEnded(TurnResult(subtype: "completed", isError: false, result: "Fine."))) }
        #expect(!seen.events.contains { if case .toolCalls = $0 { true } else { false } })
    }

    @Test func aReviewIsStoppedByItsReviewersTurn() async throws {
        try await startReview("only the parser")
        #expect(sent("review/start")[0]["params"]?["target"] == ["type": "custom", "instructions": "only the parser"])
        try await runner.interrupt()  // before the reviewer's turn is known: sent once it is
        #expect(sent("turn/interrupt").isEmpty)
        note("turn/started", #""turn":{"id":"inner"}"#)
        try await wait { !sent("turn/interrupt").isEmpty }
        #expect(sent("turn/interrupt")[0]["params"]?["turnId"] == "inner")
        note("turn/completed", #""turn":{"id":"R","status":"interrupted"}"#)
        try await wait { runner.currentState == .idle }
    }

    /// What Codex wrote right before it ended counts, also when the app ends it.
    @Test func theLastOutputIsReadBeforeTheProcessIsOver() async throws {
        try await start(); try await startTurn()
        for i in 0..<200 { note("item/agentMessage/delta", #""itemId":"m","delta":"\#(i) ""#) }
        note("turn/completed", #""turn":{"id":"U","status":"completed"}"#)
        await runner.shutdown()
        try await wait("the turn's end") { seen.events.contains { if case .turnEnded = $0 { true } else { false } } }
        #expect(runner.failureText == nil && runner.currentState == .exited(status: 0))
    }
}
