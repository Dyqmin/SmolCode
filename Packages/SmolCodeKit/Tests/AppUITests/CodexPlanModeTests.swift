import AppCore
import Foundation
import ReadModel
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// Plan mode of a harness that proposes a plan and waits for nothing (ADRs 0072, 0236), against `FakeCodex`, which acts as codex-facts has it.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct CodexPlanModeTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "codex-plan-\(UUID().uuidString)").resolvingSymlinksInPath()
    let model: AppModel
    let codex = FakeCodex(), defaults = MemoryDefaults()
    let id: SessionID

    init() throws {
        model = try Self.makeModel(root, defaults)
        model.harnesses.codex.launcher = codex
        id = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: id)
    }

    private static func makeModel(_ root: URL, _ defaults: UserDefaults) throws -> AppModel {
        try FileManager.default.createDirectory(at: root.appending(path: "codex/sessions"), withIntermediateDirectories: true)
        return try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                            inMemoryIndex: true, defaults: defaults)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done())
    }
    private func turns() -> [JSONValue] { codex.sent(id, "turn/start") }
    private func mode(_ turn: JSONValue?) -> String? { turn?["collaborationMode"]?["mode"]?.stringValue }
    private func sandbox(_ turn: JSONValue?) -> String? { turn?["sandboxPolicy"]?["type"]?.stringValue }
    private func end() async {
        await model.services.pool.shutdownAll()
        try? FileManager.default.removeItem(at: root)
    }

    /// `/plan <text>`, answered with a plan that waits.
    private func proposed(_ text: String = "# Add hello") async throws -> ProposedPlan {
        await model.plans.command("Add hello", in: id)
        codex.proposePlan(id, text)
        try await wait { model.plans.pending(in: id) != nil && model.runtimes[id]?.isTurnActive == false }
        return try #require(model.plans.pending(in: id))
    }

    @Test func slashPlanTogglesAndPlansReadOnly() async throws {
        await model.setMode(.auto, for: id)
        await model.plans.command("", in: id)
        #expect(model.plans.isPlanMode(id) && model.currentMode(id) == .plan)
        await model.plans.command("", in: id)
        #expect(!model.plans.isPlanMode(id) && model.currentMode(id) == .auto && codex.sessions.isEmpty)

        await model.plans.command("Add hello", in: id)
        let turn = try #require(turns().first)
        #expect(codex.prompts(id) == ["Add hello"] && mode(turn) == "plan" && sandbox(turn) == "readOnly")
        #expect(turn["approvalPolicy"] == "on-request" && turn["approvalsReviewer"] == "auto_review")
        // A model wasn't picked: the thread's own goes along, as Codex refuses a mode without one.
        #expect(turn["collaborationMode"]?["settings"] == ["model": "thread-model", "reasoning_effort": .null, "developer_instructions": .null])
        await end()
    }

    /// An ordinary Session's turns are as they were: no mode is named.
    @Test func withoutPlanModeNothingIsSaidOfIt() async throws {
        await model.send("Go")
        #expect(turns().count == 1 && turns()[0]["collaborationMode"] == nil && sandbox(turns()[0]) == "workspaceWrite")
        await end()
    }

    @Test func acceptingIsTheNextMessageInTheModeItHad() async throws {
        let plan = try await proposed()
        #expect(plan.title == "Add hello" && model.runtimes[id]?.waiting == .plan(plan) && model.runtimes[id]?.pendingRequests.isEmpty == true)
        #expect(model.attention.state(of: id) == .needsYou && !model.attention.isTurnLive(id))
        #expect(model.plans.choices(in: id)?.modes == [.auto])
        await model.plans.answer(.accept(then: nil), to: plan, in: id)
        await model.plans.answer(.accept(then: nil), to: plan, in: id)  // a second click
        #expect(codex.prompts(id) == ["Add hello", "Implement the plan."])
        #expect(mode(turns().last) == "default" && sandbox(turns().last) == "workspaceWrite" && turns().last?["approvalsReviewer"] == "user")
        #expect(!model.plans.isPlanMode(id) && model.plans.pending(in: id) == nil && model.attention.state(of: id) == .working)
        // Told once: the thread stays in the default mode.
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        await model.send("More")
        #expect(turns().count == 3 && mode(turns().last) == nil)
        await end()
    }

    @Test func acceptingIntoAModeHoldsForTheSessionOnly() async throws {
        let plan = try await proposed()
        await model.plans.answer(.accept(then: .auto), to: plan, in: id)
        #expect(turns().last?["approvalsReviewer"] == "auto_review" && model.currentMode(id) == .auto)
        let next = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: next)
        #expect(model.currentMode(next) == .manual)
        await end()
    }

    @Test func revisingGoesOnPlanningWithTheComments() async throws {
        var plan = try await proposed()
        model.plans.add(PlanComment(quote: "hello", text: "Say hi instead", range: NSRange(location: 0, length: 5)), to: plan, in: id)
        model.plans.show()
        await model.plans.answer(.revise("Keep it short"), to: plan, in: id)
        #expect(!model.plans.isShown)  // nothing to read there until the next plan
        #expect(codex.prompts(id).last == "On selected text:\n> hello\nSay hi instead\n\nKeep it short")
        #expect(mode(turns().last) == "plan" && sandbox(turns().last) == "readOnly" && model.plans.pending(in: id) == nil)
        #expect(model.plans.comments(on: plan, in: id).isEmpty)
        codex.proposePlan(id, "# Say hi")
        try await wait { model.plans.pending(in: id) != nil }
        plan = try #require(model.plans.pending(in: id))
        #expect(plan.title == "Say hi")
        await end()
    }

    @Test func rejectingSendsNothingAndStaysInPlanMode() async throws {
        let plan = try await proposed()
        await model.plans.answer(.reject, to: plan, in: id)
        #expect(turns().count == 1 && model.plans.pending(in: id) == nil && model.plans.isPlanMode(id))
        #expect(model.attention.state(of: id) != .needsYou)
        await end()
    }

    /// Looking elsewhere, or a process stopped for being idle, takes nothing away; writing something else does.
    @Test func aWaitingPlanStaysUntilTheUserGoesOn() async throws {
        let plan = try await proposed()
        _ = model.startNewSession(folder: root)
        model.attention.update()  // the app does when a signal changes
        #expect(model.attention.state(of: id) == .needsYou && model.attention.needsYou.contains(id) && model.attention.nextNeedingYou == id)
        await model.runtimes[id]?.runner.shutdown()
        model.select(id)
        #expect(model.plans.pending(in: id) == plan && model.runtimes[id]?.runner.isProcessRunning == false)
        await model.plans.answer(.accept(then: nil), to: plan, in: id)
        // The new process resumed a thread that was still in plan mode.
        #expect(codex.sessions.count == 2 && codex.sent(id, "thread/resume").count == 1 && codex.prompts(id) == ["Implement the plan."])
        #expect(mode(turns().last) == "default")
        await end()
    }

    @Test func aMessageInsteadOfAnAnswerClosesThePlan() async throws {
        _ = try await proposed()
        await model.send("What about tests?")
        #expect(model.plans.pending(in: id) == nil && mode(turns().last) == "plan")
        await end()
    }

    @Test func anAcceptanceThatDidntGoOutLeavesThePlanThere() async throws {
        let plan = try await proposed()
        await model.runtimes[id]?.runner.shutdown()
        codex.errors.withLock { $0["thread/resume"] = "locked" }
        await model.plans.answer(.accept(then: nil), to: plan, in: id)
        #expect(model.plans.pending(in: id) == plan && model.plans.isPlanMode(id) && model.composer.prefill == nil)
        #expect(model.processStatus?.contains("locked") == true)
        codex.errors.withLock { $0 = [:] }
        await model.plans.answer(.accept(then: nil), to: plan, in: id)
        #expect(codex.prompts(id) == ["Implement the plan."])
        await end()
    }

    /// It would be done instead of planned.
    @Test func aMessageToPlanDoesntJoinARunningTurn() async throws {
        await model.send("Go")
        let planning = Task { await model.plans.command("Add hello", in: id) }
        try await wait { model.runtimes[id]?.pendingPrompts.last?.text == "Add hello" || codex.sent(id, "turn/steer").count > 0 }
        for _ in 0..<50 { await Task.yield() }
        #expect(turns().count == 1 && codex.sent(id, "turn/steer").isEmpty)
        codex.endTurn(id)
        await planning.value
        #expect(codex.prompts(id) == ["Go", "Add hello"] && mode(turns().last) == "plan")
        await model.send("And goodbye")  // the turn plans too
        #expect(codex.sent(id, "turn/steer").count == 1)
        await end()
    }

    /// Codex takes a goal in plan mode, and then does nothing.
    @Test func aGoalIsRefusedInPlanMode() async throws {
        await model.send("Go")
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        await model.plans.command("", in: id)
        await #expect(throws: CodexError.self) { try await model.runtimes[id]!.pursue("Tests pass", resuming: false, shownAs: nil, promptRows: 0) }
        #expect(codex.sent(id, "thread/goal/set").isEmpty && model.runtimes[id]?.isTurnActive == false)
        await end()
    }

    /// The question comes in the turn and Codex waits for it: the card answers it.
    @Test func aBlockingQuestionIsAnswered() async throws {
        await model.plans.command("Add hello", in: id)
        func ask(_ request: Int) {
            codex.connection(id)?.emit(#"{"id":\#(request),"method":"item/tool/requestUserInput","params":{"threadId":"\#(codex.thread(id))","turnId":"turn-0","itemId":"i\#(request)","questions":[{"id":"add_tests","header":"Add tests?","question":"Should I add tests?","isOther":true,"isSecret":false,"options":[{"label":"Yes (Recommended)","description":"Focused ones."},{"label":"No","description":"None."}]}],"isBlocking":true,"autoResolutionMs":null}}"#)
        }
        func answer(_ request: Int) throws -> JSONValue? {
            try codex.connection(id)?.written.map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
                .first { $0["id"] == .number(Double(request)) && $0["result"] != nil }?["result"]
        }
        for (n, picked) in [(900, ["Should I add tests?": "No"]), (901, [:])] {
            ask(n)
            try await wait { model.runtimes[id]?.waiting != nil }
            guard case .request(let request)? = model.runtimes[id]?.waiting else { Issue.record("not a request"); return }
            #expect(request.isQuestion && model.attention.state(of: id) == .needsYou && model.attention.isTurnLive(id))
            await model.prompts.respond(request, .answer(request, answers: picked), in: try #require(model.runtimes[id]))
            #expect(try answer(n) == ["answers": picked.isEmpty ? [:] : ["add_tests": ["answers": ["No"]]]])
            try await wait { model.runtimes[id]?.waiting == nil }
        }
        await end()
    }

    /// Per Session: only what a planning Session starts for itself plans too, as it may be no looser (ADR 0205).
    @Test func noOtherSessionStartsInIt() async throws {
        let driver = model.harnesses.codex
        await model.setMode(.auto, for: id)
        await model.setMode(.plan, for: id)
        let new = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: new)
        #expect(!model.plans.isPlanMode(new) && model.currentMode(new) == .auto)
        for use in [HarnessInheritance.fork, .sideChat] {
            let other = SessionID(UUID().uuidString)
            driver.inherit(from: id, to: other, as: use)
            #expect(driver.mode(of: other) == .auto)
        }
        let child = SessionID("child"), child2 = SessionID("child2")
        driver.inherit(from: id, to: child, as: .nested(model: nil, effort: nil, mode: nil))
        #expect(driver.mode(of: child) == .plan)
        await model.setMode(.manual, for: id)
        #expect(!model.plans.isPlanMode(id))
        driver.inherit(from: id, to: child2, as: .nested(model: nil, effort: nil, mode: nil))
        #expect(driver.mode(of: child2) == .manual)
        await end()
    }

    // MARK: After a restart

    nonisolated private static let thread = SessionID(CodexIndexSample.thread)
    nonisolated private static func event(_ json: String) -> String { #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"event_msg","payload":\#(json)}"# + "\n" }
    nonisolated private static func item(_ turn: String, _ json: String) -> String {
        event(#"{"type":"item_completed","thread_id":"\#(thread.rawValue)","turn_id":"\#(turn)","item":\#(json)}"#)
    }
    nonisolated private static func prompt(_ turn: String) -> String { item(turn, #"{"type":"UserMessage","id":"\#(turn)-p","content":[{"type":"text","text":"Hi"}]}"#) }
    nonisolated private static func end(_ turn: String, _ type: String = "task_complete") -> String { event(#"{"type":"\#(type)","turn_id":"\#(turn)"}"#) }
    nonisolated private static let planned = prompt("t1") + item("t1", ##"{"type":"Plan","id":"plan-1","text":"# Add hello\n\n- One"}"##)

    private var rollout: URL { root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(Self.thread.rawValue).jsonl") }

    /// A Codex Session from an earlier run of the app, still in plan mode, opened in a new one.
    private func opened(_ lines: String) async throws -> AppModel {
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        let meta = #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(Self.thread.rawValue)","cwd":"\#(root.path)","source":"vscode"}}"# + "\n"
        try (meta + lines).write(to: rollout, atomically: true, encoding: .utf8)
        await model.harnesses.codex.setPlanMode(true, for: Self.thread)
        return try await reopened()
    }

    private func reopened() async throws -> AppModel {
        let next = try Self.makeModel(root, defaults)
        next.harnesses.codex.launcher = codex
        await next.indexInBackground()
        next.select(Self.thread)
        try await wait { next.transcript?.rows.isEmpty == false }
        return next
    }

    @Test func afterARestartAnOpenedSessionShowsItsPlanAgain() async throws {
        let next = try await opened(Self.planned + Self.end("t1")), id = Self.thread
        try await wait { next.plans.pending(in: id) != nil }
        let plan = try #require(next.plans.pending(in: id))
        #expect(plan == ProposedPlan(id: "plan-1", text: "# Add hello\n\n- One"))
        next.attention.update()
        #expect(next.attention.needsYou == [id] && next.runtimes.isEmpty && codex.sessions.isEmpty)  // viewing starts nothing
        next.select(nil)
        #expect(next.plans.pending(in: id) == plan && next.attention.state(of: id) == .needsYou)
        next.select(id)
        await next.plans.answer(.accept(then: nil), to: plan, in: id)
        #expect(codex.prompts(id) == ["Implement the plan."] && next.plans.pending(in: id) == nil && !next.plans.isPlanMode(id))
        await next.services.pool.shutdownAll()
        await end()
    }

    @Test func aMessageClosesAPlanFoundInTheTranscript() async throws {
        let next = try await opened(Self.planned + Self.end("t1")), id = Self.thread
        try await wait { next.plans.pending(in: id) != nil }
        await next.send("What about tests?")
        #expect(next.plans.pending(in: id) == nil && codex.prompts(id) == ["What about tests?"])
        await next.services.pool.shutdownAll()
        await end()
    }

    @Test func anAnswerThatCouldntGoOutLeavesTheFoundPlanThere() async throws {
        let next = try await opened(Self.planned + Self.end("t1")), id = Self.thread
        try await wait { next.plans.pending(in: id) != nil }
        let plan = try #require(next.plans.pending(in: id))
        codex.errors.withLock { $0["thread/resume"] = "locked" }
        await next.plans.answer(.accept(then: nil), to: plan, in: id)
        #expect(next.plans.pending(in: id) == plan && next.plans.isPlanMode(id) && codex.prompts(id).isEmpty)
        await next.services.pool.shutdownAll()
        await end()
    }

    /// Codex isn't told, so its file still ends with the plan.
    @Test func aRejectedPlanStaysAway() async throws {
        var next = try await opened(Self.planned + Self.end("t1"))
        let id = Self.thread
        try await wait { next.plans.pending(in: id) != nil }
        await next.plans.answer(.reject, to: try #require(next.plans.pending(in: id)), in: id)
        #expect(next.plans.pending(in: id) == nil && codex.sessions.isEmpty)
        next = try await reopened()
        #expect(next.plans.isPlanMode(id))
        #expect(await next.harnesses.codex.waitingPlan(of: id) == nil)
        await end()
    }

    /// It goes on in Codex's own TUI while the Session is open here.
    @Test func aPlanAnsweredElsewhereGoesAway() async throws {
        let next = try await opened(Self.planned + Self.end("t1")), id = Self.thread
        try await wait { next.plans.pending(in: id) != nil }
        let file = try FileHandle(forWritingTo: rollout)
        try file.seekToEnd()
        try file.write(contentsOf: Data((Self.prompt("t2") + Self.end("t2")).utf8))
        try file.close()
        await next.transcript?.refresh()
        try await wait { next.plans.pending(in: id) == nil }
        await end()
    }

    @Test(arguments: [planned, planned + end("t1", "turn_aborted"), planned + end("t1") + prompt("t2") + end("t2"), prompt("t1") + end("t1")])
    func onlyAnUnansweredPlanOfAFinishedTurnWaits(_ lines: String) async throws {
        let next = try await opened(lines)
        #expect(await next.harnesses.codex.waitingPlan(of: Self.thread) == nil)
        await end()
    }

    @Test func outsidePlanModeNoPlanWaits() async throws {
        let next = try await opened(Self.planned + Self.end("t1"))
        #expect(await next.harnesses.codex.waitingPlan(of: Self.thread) != nil)
        await next.harnesses.codex.setPlanMode(false, for: Self.thread)
        #expect(await next.harnesses.codex.waitingPlan(of: Self.thread) == nil)
        await end()
    }
}
