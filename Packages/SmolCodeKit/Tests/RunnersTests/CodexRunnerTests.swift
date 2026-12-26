import AppCore
import Foundation
import Testing
@testable import Runners

/// `CodexRunner` against a scripted app-server (message shapes: codex-facts.md).
@MainActor
struct CodexRunnerTests {
    final class Launcher: CodexLaunching {
        let connection = InMemoryConnection()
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
}
