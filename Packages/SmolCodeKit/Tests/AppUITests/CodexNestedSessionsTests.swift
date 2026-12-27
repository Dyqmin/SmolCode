import AppCore
import Foundation
import ReadModel
import Runners
@testable import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI

/// One in-memory `codex app-server` per launch. It answers what a start and a turn ask; the test ends the turns.
final class FakeCodex: CodexLaunching {
    private let all = Mutex<[(SessionID, InMemoryConnection)]>([])
    /// The file a revert moves the thread to.
    let revertedFile = Mutex<URL?>(nil)
    /// The file a new thread is written to, when it says.
    let startedFile = Mutex<URL?>(nil)
    /// More answers, by method.
    let answers = Mutex<[String: String]>([:])
    /// Methods that fail in the processes started from now on, with these messages.
    let errors = Mutex<[String: String]>([:])
    /// Each Session's thread, and those nothing was said in: Codex refuses to resume them (codex-facts).
    private let threads = Mutex<(latest: [SessionID: String], unused: Set<String>)>(([:], []))
    /// The mode each thread is in, by the last turn that named one: it stays until another does, in a new process too (codex-facts).
    private let modes = Mutex<[String: String]>([:])
    func mode(ofThread thread: String) -> String { modes.withLock { $0[thread] } ?? "default" }
    func thread(_ id: SessionID) -> String { threads.withLock { $0.latest[id] } ?? "thread-\(id.rawValue)" }
    var sessions: [SessionID] { all.withLock { $0.map(\.0) } }
    func connection(_ id: SessionID) -> InMemoryConnection? { all.withLock { $0.last { $0.0 == id }?.1 } }

    func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection {
        let c = InMemoryConnection()
        all.withLock { $0.append((session, c)) }
        let revertedFile = revertedFile.withLock { $0?.path ?? "" }
        let started = startedFile.withLock { $0.map { #","path":"\#($0.path)""# } ?? "" }
        let answers = answers.withLock { $0 }, errors = errors.withLock { $0 }
        Task.detached { [self] in
            func open(_ id: String, _ more: String = "") -> String { #"{"thread":{"id":"\#(id)"\#(started)},"model":"thread-model","reasoningEffort":null\#(more)}"# }
            var answered = 0, turns = 0
            while !Task.isCancelled {
                let lines = c.written
                for line in lines.dropFirst(answered) {
                    guard let j = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), let id = j["id"]?.doubleValue else { continue }
                    if let method = j["method"]?.stringValue, let message = errors[method] {
                        c.emit(#"{"id":\#(Int(id)),"error":{"code":-32603,"message":"\#(message)"}}"#)
                        continue
                    }
                    let method = j["method"]?.stringValue, named = j["params"]?["threadId"]?.stringValue
                    if method == "thread/resume", let named, threads.withLock({ $0.unused.contains(named) }) {
                        c.emit(#"{"id":\#(Int(id)),"error":{"code":-32600,"message":"no rollout found for thread id \#(named)"}}"#)
                        continue
                    }
                    if method == "turn/start" || method == "review/start", let named { threads.withLock { _ = $0.unused.remove(named) } }
                    if let mode = j["params"]?["collaborationMode"], let named, method == "turn/start" || method == "thread/settings/update" {
                        guard mode["settings"]?["model"]?.stringValue != nil else {
                            c.emit(#"{"id":\#(Int(id)),"error":{"code":-32600,"message":"Invalid request: missing field `model`"}}"#)
                            continue
                        }
                        modes.withLock { $0[named] = mode["mode"]?.stringValue }
                    }
                    let result: String? = switch method {
                    case "initialize": "{}"
                    case "thread/start": open(threads.withLock {
                        // Every new thread has an ID of its own.
                        let last = $0.latest[session], new = last.map { $0 + "-again" } ?? "thread-\(session.rawValue)"
                        $0.latest[session] = new
                        $0.unused.insert(new)
                        return new
                    })
                    // Only a resume says the mode; a fork starts in the default one.
                    case "thread/resume": open(known(session), #","collaborationMode":{"mode":"\#(mode(ofThread: known(session)))"}"#)
                    case "thread/fork": open(known(session))
                    case "thread/revert": #"{"thread":{"id":"\#(named ?? "")","path":"\#(revertedFile)"}}"#
                    case "turn/start": #"{"turn":{"id":"turn-\#(turns)"}}"#
                    case "thread/name/set", "turn/steer": "{}"
                    case "model/list": #"{"data":[]}"#
                    case "thread/compact/start": "{}"
                    case "thread/goal/get": #"{"goal":null}"#
                    case "thread/goal/set", "thread/goal/clear", "thread/settings/update": "{}"
                    case "review/start": #"{"turn":{"id":"review"}}"#
                    case "skills/list": nil  // unanswered: the files' list stays
                    case "config/read": #"{"config":{}}"#
                    case "config/value/write", "config/mcpServer/reload": "{}"
                    case "mcpServerStatus/list": #"{"data":[]}"#
                    case let method?: answers[method]
                    default: nil
                    }
                    if method == "turn/start" { turns += 1 }
                    if let result { c.emit(#"{"id":\#(Int(id)),"result":\#(result)}"#) }
                }
                answered = lines.count
                try? await Task.sleep(for: .milliseconds(2))
                if c.terminated { return }
            }
        }
        return c
    }

    private func known(_ session: SessionID) -> String {
        threads.withLock { all in
            let known = all.latest[session] ?? "thread-\(session.rawValue)"
            all.latest[session] = known
            return known
        }
    }

    func sent(_ id: SessionID, _ method: String) -> [JSONValue] {
        (connection(id)?.written ?? []).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            .filter { $0["method"]?.stringValue == method }.compactMap { $0["params"] }
    }
    func prompts(_ id: SessionID) -> [String] { sent(id, "turn/start").compactMap { $0["input"]?.arrayValue?.last?["text"]?.stringValue } }
    func endTurn(_ id: SessionID, _ text: String = "Done.") {
        let turn = sent(id, "turn/start").count - 1, thread = thread(id)
        connection(id)?.emit(#"{"method":"item/completed","params":{"threadId":"\#(thread)","item":{"type":"agentMessage","id":"m\#(turn)","text":"\#(text)"}}}"#)
        connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"\#(thread)","turn":{"id":"turn-\#(turn)","status":"completed"}}}"#)
    }
    /// The turn ends with a plan, as Codex's do in plan mode: an item, and nothing that waits.
    func proposePlan(_ id: SessionID, _ text: String) {
        let turn = sent(id, "turn/start").count - 1, thread = thread(id)
        for part in [#""method":"item/started","params":{"threadId":"\#(thread)","item":{"type":"plan","id":"plan\#(turn)","text":""}}"#,
                     #""method":"item/plan/delta","params":{"threadId":"\#(thread)","itemId":"plan\#(turn)","delta":"\#(text)"}"#,
                     #""method":"item/completed","params":{"threadId":"\#(thread)","item":{"type":"plan","id":"plan\#(turn)","text":"\#(text)"}}"#,
                     #""method":"turn/completed","params":{"threadId":"\#(thread)","turn":{"id":"turn-\#(turn)","status":"completed"}}"#] {
            connection(id)?.emit("{\(part)}")
        }
    }
    /// The tools a thread was started with, by namespace.
    func tools(_ id: SessionID) -> [String: [String]] {
        let spaces = sent(id, "thread/start").first?["dynamicTools"]?.arrayValue ?? []
        return Dictionary(uniqueKeysWithValues: spaces.map { s in
            (s["name"]?.stringValue ?? "", (s["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue })
        })
    }
}

/// Nested Sessions of a Codex Session (ADR 0205), through the app's own code.
@MainActor
struct CodexNestedSessionsTests {
    private let background = String(repeating: "The parser was rewritten and its API must stay. ", count: 3)

    private func makeModel() async throws -> (AppModel, FakeCodex, SessionID, URL) {
        let support = FileManager.default.temporaryDirectory.appending(path: "codex-nested-\(UUID().uuidString)").resolvingSymlinksInPath()
        let folder = support.appending(path: "client-app")
        for dir in [folder, support.appending(path: "codex/sessions")] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support, codexHome: support.appending(path: "codex")),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        func offered(_ id: String) -> CodexCatalog.Model {
            .init(id: id, name: id, summary: "", efforts: ["low", "medium", "ultra"].map { .init(id: $0, summary: "") }, defaultEffort: "low")
        }
        model.harnesses.codex.store(CodexCatalog(models: [offered("big"), offered("small")], configModel: "small", configEffort: "low"))
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        let parent = model.startNewSession(folder: folder)
        model.setDraftHarness(.codex, for: parent)
        model.harnesses.codex.pick(for: parent) { $0 = CodexPicks(mode: .auto, model: "big", effort: "medium") }
        await model.send("Fix the parser")
        try #require(codex.sessions == [parent])
        return (model, codex, parent, support)
    }

    private func call(_ args: [String: JSONValue], _ id: String = "t1") -> AppToolCall { AppToolCall(arguments: .object(args), toolUseID: id) }
    private func brief(_ more: [String: JSONValue] = [:]) -> [String: JSONValue] {
        ["initiation": "user_asked", "title": "Parser docs", "prompt": "Write the docs of `parse()`.", "background": .string(background)].merging(more) { $1 }
    }
    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "\(what)")
    }

    @Test func aChildRunsWithCodexAndReportsBack() async throws {
        let (model, codex, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(codex.tools(parent)[AppToolNames.server("session")] == ["start_session", "hand_off_to_session", "dismiss_task", "message_session"])
        #expect(codex.tools(parent)[AppToolNames.server("pr")] == ["get_status"])

        let answer = await model.nestedWork.startSessionCall(parent, call(brief(["effort": "ultra", "model": "small"])))
        #expect(!answer.isError, "\(answer.text)")
        let r = try #require(model.nested.record(toolUse: "t1")), child = try #require(r.child)
        #expect(model.harness(of: child) == .codex && codex.sessions == [parent, child])
        #expect(r.effort == nil && r.model == nil && !r.fork)  // above its own; not Codex's to pick
        let turn = try #require(codex.sent(child, "turn/start").first)
        #expect(turn["model"] == "big" && turn["effort"] == "medium" && turn["approvalsReviewer"] == "auto_review")
        let sent = try #require(codex.prompts(child).first)
        #expect(sent.hasPrefix("<system-reminder>\nCodex started this session") && sent.contains("Write the docs of `parse()`."))
        #expect(codex.tools(child)[AppToolNames.server("session")] == nil && codex.tools(child)[AppToolNames.server("turn")] != nil)
        #expect(try model.store.assignment(of: child)?.sectionId == model.store.assignment(of: parent)?.sectionId)

        codex.endTurn(child, "Wrote docs.md")
        try await eventually("a note") { model.nested.notes.count == 1 }
        codex.endTurn(parent)
        try await eventually("the parent goes on") { codex.prompts(parent).count == 2 }
        let note = codex.prompts(parent)[1]
        #expect(NestedSessions.isNote(note) && note.contains("Its last message:\nWrote docs.md"))
        try await eventually("the note is delivered") { model.nested.notes.isEmpty }

        // A follow-up reaches the child as Codex's words.
        #expect(await !model.nestedWork.messageSessionCall(parent, call(["session": .string(r.name), "message": "Use Swift 6."], "t2")).isError)
        #expect(codex.prompts(child).last?.contains("written by Codex") == true)
        await model.services.pool.shutdownAll()
    }

    /// Codex writes a call's line only once it's answered, so the open offer is a live row.
    @Test func anOpenOfferIsALiveRow() async throws {
        let (model, _, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let waiting = Task { await model.nestedWork.startSessionCall(parent, call(["initiation": "offer", "title": "Parser docs"])) }
        try await eventually("the card") { model.nested.openOffer(of: parent) != nil }
        func offers() -> [NestedCard] { model.nestedWork.withOpenOffer(model.runtime(for: parent)?.liveRows(openRun: false) ?? [], of: model.transcript).compactMap { if case .offer(let card) = $0 { card } else { nil } } }
        #expect(offers().map(\.look) == [.offer] && model.attention.state(of: parent) == .needsYou)
        model.nestedWork.answerOffer(try #require(offers().first).record.id, .here)
        #expect(await waiting.value.text.contains("Do it here"))
        #expect(offers().isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// The fork is made while the call is open, so it has the running turn too (ADR 0211).
    @Test func aTaskInProgressMovesToAFork() async throws {
        let (model, codex, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let answer = await model.nestedWork.handOffCall(parent, call(["title": "Parser fix", "remaining_plan": "Fix `parse()`, then run the tests."]))
        #expect(!answer.isError && answer.text.hasPrefix("Moved: [Parser fix](#session-"), "\(answer.text)")
        let child = try #require(model.nested.record(toolUse: "t1")?.child)
        let fork = try #require(codex.sent(child, "thread/fork").first)
        #expect(fork["threadId"]?.stringValue == "thread-\(parent.rawValue)" && fork["lastTurnId"] == nil)
        let turn = try #require(codex.sent(child, "turn/start").first)
        #expect(turn["model"] == "big" && turn["effort"] == "medium" && turn["approvalsReviewer"] == "auto_review")
        let sent = try #require(codex.prompts(child).first)
        #expect(sent.contains("Codex moved the task") && sent.hasSuffix("Fix `parse()`, then run the tests."))
        codex.endTurn(parent)
        codex.endTurn(child, "Parser fixed")
        try await eventually("the parent hears of it") { codex.prompts(parent).count == 2 }
        #expect(codex.prompts(parent)[1].contains("Parser fixed"))
        await model.services.pool.shutdownAll()
    }

    @Test func aForkNeedsNoBackgroundAndKeepsTheEffort() async throws {
        let (model, codex, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let answer = await model.nestedWork.startSessionCall(parent, call(["initiation": "user_asked", "title": "Docs", "prompt": "Write them.", "context": "fork", "effort": "low"]))
        #expect(!answer.isError, "\(answer.text)")
        let r = try #require(model.nested.record(toolUse: "t1")), child = try #require(r.child)
        #expect(r.fork && r.effort == nil && codex.sent(child, "thread/fork").count == 1 && codex.sent(child, "thread/start").isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// It had to wait: the turn that moved it is the last it keeps, not what the parent did since.
    @Test func aMovedTaskThatWaitsKeepsTheTurnThatMovedIt() async throws {
        let (model, codex, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        func event(_ json: String) -> String { #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"event_msg","payload":\#(json)}"# }
        func item(_ turn: String, _ id: String) -> String { event(#"{"type":"item_completed","turn_id":"\#(turn)","item":{"type":"AgentMessage","id":"\#(id)","content":[]}}"#) }
        let file = support.appending(path: "codex/sessions/rollout-2026-12-26T10-00-00-01a2b230-4836-7410-99df-429e538d9977.jsonl")
        try [#"{"type":"session_meta","payload":{"id":"01a2b230-4836-7410-99df-429e538d9977","cwd":"/x","source":"vscode"}}"#, item("u1", "t9"), item("u1", "m1"),
             event(#"{"type":"task_complete","turn_id":"u1"}"#), item("u2", "m2"), event(#"{"type":"task_complete","turn_id":"u2"}"#), ""]
            .joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        try model.store.noteThread("01a2b230-4836-7410-99df-429e538d9977", of: parent, harness: .codex)
        try await model.indexer.filesChanged([file])
        model.services.pool.policy.maxRunning = 1
        let answer = await model.nestedWork.handOffCall(parent, call(["title": "Parser fix", "remaining_plan": "Fix it."], "t9"))
        #expect(!answer.isError && answer.text.contains("not running yet"))
        codex.endTurn(parent)
        try await eventually("it starts") { model.nested.record(toolUse: "t9")?.state == .started }
        let child = try #require(model.nested.record(toolUse: "t9")?.child)
        #expect(codex.sent(child, "thread/fork").first?["lastTurnId"] == "u1")
        await model.services.pool.shutdownAll()
    }

    @Test func aDismissalGoesWithTheNextMessageUnseen() async throws {
        let (model, codex, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        _ = await model.nestedWork.startSessionCall(parent, call(brief(["initiation": "own_initiative"])))
        codex.endTurn(parent)
        try await eventually("idle") { !model.attention.isTurnLive(parent) }
        model.nestedWork.dismissSuggestion(try #require(model.nested.record(toolUse: "t1")).id)
        await model.send("What's left?")
        let last = try #require(codex.prompts(parent).last)
        #expect(last.contains("dismissed your suggestion") && last.hasSuffix("What's left?"))
        #expect(model.runtime(for: parent)?.pendingPrompt == "What's left?" && model.nested.notes.isEmpty)
        await model.services.pool.shutdownAll()
    }
}
