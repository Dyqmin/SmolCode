import AppCore
import Foundation
import ReadModel
import Runners
@testable import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI

/// One in-memory `claude` per launch, found by Session.
final class ManyLauncher: HeadlessLaunching {
    let held = Mutex(false)
    private let all = Mutex<[(SessionID, InMemoryConnection)]>([])
    private let launches = Mutex<[SessionLaunch]>([])
    private let arguments = Mutex<[SessionID: [String]]>([:])
    func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection {
        let c = InMemoryConnection()
        all.withLock { $0.append((command.launch.sessionID, c)) }
        launches.withLock { $0.append(command.launch) }
        arguments.withLock { $0[command.launch.sessionID] = command.extraArguments }
        for _ in 0..<1000 where held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }  // a test that's wrong ends too
        return c
    }
    var sessions: [SessionID] { all.withLock { $0.map(\.0) } }
    func launch(_ id: SessionID) -> SessionLaunch? { launches.withLock { $0.last { $0.sessionID == id } } }
    func arguments(_ id: SessionID) -> [String] { arguments.withLock { $0[id] ?? [] } }
    func connection(_ id: SessionID) -> InMemoryConnection? { all.withLock { $0.last { $0.0 == id }?.1 } }
    /// The user messages a Session's process was sent.
    func prompts(_ id: SessionID) -> [String] {
        (connection(id)?.written ?? []).compactMap { line in
            guard let j = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), j["type"]?.stringValue == "user" else { return nil }
            return j["message"]?["content"]?.stringValue
        }
    }
}

/// Nested Sessions through the app's own code (ADR 0205), on in-memory processes.
@MainActor
struct NestedSessionsTests {
    private let background = String(repeating: "The parser was rewritten and its API must stay. ", count: 3)

    private func makeModel() async throws -> (AppModel, ManyLauncher, SessionID, URL) {
        let support = FileManager.default.temporaryDirectory.appending(path: "nested-\(UUID().uuidString)")
        let folder = support.appending(path: "client-app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = ManyLauncher()
        model.harnesses.claude.launcher = launcher
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        let parent = model.startNewSession(folder: folder)
        await model.send("Fix the parser")
        try #require(launcher.sessions == [parent])
        return (model, launcher, parent, support)
    }

    private func call(_ args: [String: JSONValue], _ id: String = "t1") -> AppToolCall { AppToolCall(arguments: .object(args), toolUseID: id) }

    private func brief(_ initiation: String, _ title: String, _ more: [String: JSONValue] = [:]) -> [String: JSONValue] {
        ["initiation": .string(initiation), "title": .string(title), "prompt": "Write the docs of `parse()`.",
         "background": .string(background)].merging(more) { $1 }
    }

    private func endTurn(_ launcher: ManyLauncher, _ id: SessionID, _ text: String = "Done.") {
        launcher.connection(id)?.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)"}"#)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "\(what)")
    }

    @Test func aSessionTheUserAskedForStartsAndReportsBack() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let answer = await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "Parser docs")))
        #expect(!answer.isError)
        let r = try #require(model.nested.record(toolUse: "t1"))
        let child = try #require(r.child)
        #expect(answer.text.contains("[Parser docs](#session-\(child.rawValue))"))
        #expect(model.selectedSessionID == parent)  // the user stays where they are
        #expect(model.cwd(of: child) == model.cwd(of: parent))
        #expect(try model.store.assignment(of: child)?.sectionId == model.store.assignment(of: parent)?.sectionId)
        let sent = try #require(launcher.prompts(child).first)
        #expect(sent.hasPrefix("<system-reminder>") && sent.contains("Write the docs of `parse()`."))
        #expect(model.runtime(for: child)?.pendingPrompt?.hasPrefix("Background (from") == true)  // without the app's rules
        #expect(model.nestedWork.tools(for: child) == nil && model.nestedWork.tools(for: parent) != nil)  // one level
        // Also in the process it starts with.
        let server = AppToolNames.server("session")
        #expect(launcher.arguments(parent).contains { $0.contains(server) } && !launcher.arguments(child).contains { $0.contains(server) })

        // The parent is still working: the report waits for its turn's end.
        endTurn(launcher, child, "Wrote docs.md")
        try await eventually("a note") { model.nested.notes.count == 1 }
        #expect(launcher.prompts(parent).count == 1)
        endTurn(launcher, parent)
        try await eventually("the parent goes on") { launcher.prompts(parent).count == 2 }
        let note = launcher.prompts(parent)[1]
        #expect(NestedSessions.isNote(note) && note.contains("Wrote docs.md"))
        try await eventually("the note is delivered") { model.nested.notes.isEmpty }
        #expect(model.runtime(for: parent)?.pendingPrompt == nil)  // not shown as the user's
        await model.services.pool.shutdownAll()
    }

    @Test func aDismissalWaitsForTheUsersNextMessage() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let answer = await model.nestedWork.startSessionCall(parent, call(brief("own_initiative", "Parser docs")))
        let r = try #require(model.nested.record(toolUse: "t1"))
        #expect(answer.text.contains(r.id) && launcher.sessions == [parent])
        endTurn(launcher, parent)
        try await eventually("idle") { !model.attention.isTurnLive(parent) }

        model.nestedWork.dismissSuggestion(r.id)
        await model.nestedWork.settle()
        #expect(launcher.prompts(parent).count == 1)
        await model.send("/compact")  // a command goes alone
        #expect(launcher.prompts(parent).last == "/compact")
        await model.send("What's left?")
        let last = try #require(launcher.prompts(parent).last)
        #expect(last.contains("dismissed your suggestion \"Parser docs\"") && last.hasSuffix("What's left?"))
        #expect(model.nested.notes.isEmpty)
        #expect(await model.nestedWork.startSessionCall(parent, call(["proposal_id": .string(r.id)], "t2")).isError)
        #expect(await model.nestedWork.dismissTaskCall(parent, call(["task_id": .string(r.id)])).text == "The card was already gone.")
        await model.services.pool.shutdownAll()
    }

    @Test func anOfferHoldsItsCallUntilTheAnswer() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        func offer(_ id: String) -> Task<(text: String, isError: Bool), Never> {
            Task { await model.nestedWork.startSessionCall(parent, call(["initiation": "offer", "title": "License"], id)) }
        }
        let first = offer("o1")
        try await eventually("the card") { model.nested.openOffer(of: parent) != nil }
        #expect(model.attention.state(of: parent) == .needsYou)
        model.attention.update()
        #expect(model.attention.shownState(of: parent) == .needsYou)  // the sidebar's too, with no Runner
        let r = try #require(model.nested.record(toolUse: "o1"))
        #expect(NestedCard(r, toolUse: "o1", offerOpen: true, parentWorks: true).look == .offer)
        model.nestedWork.setNestedOptions(NestedOptions(worktree: false, model: "haiku", effort: "low", mode: .plan), of: r.id)
        model.nestedWork.answerOffer(r.id, .newSession)
        #expect(await first.value.text.contains(r.id))
        #expect(model.attention.state(of: parent) == .working)

        // The brief comes with the second call, on the options the user chose.
        #expect(await model.nestedWork.startSessionCall(parent, call(["proposal_id": .string(r.id)], "o2")).isError)
        let started = await model.nestedWork.startSessionCall(parent, call(["proposal_id": .string(r.id), "prompt": "Add it.", "background": .string(background)], "o2"))
        #expect(!started.isError, "\(started.text)")
        let child = try #require(model.nested.record(toolUse: "o2")?.child)
        #expect(model.harnesses.claude.sessionModel(child) == "haiku" && model.harnesses.claude.sessionEffort(child) == .low && model.plans.isPlanMode(child))
        let now = try #require(model.nested.records[r.id])
        #expect(NestedCard(now, toolUse: "o1", offerOpen: false, parentWorks: true).look == .line("New session"))
        #expect(NestedCard(now, toolUse: "o2", offerOpen: false, parentWorks: true).look == .child)

        let here = offer("o3")
        try await eventually("the second card") { model.nested.openOffer(of: parent) != nil }
        model.nestedWork.answerOffer(try #require(model.nested.openOffer(of: parent)).id, .here)
        #expect(await here.value.text.contains("Do the task in this session"))

        let stopped = offer("o4")
        try await eventually("the third card") { model.nested.openOffer(of: parent) != nil }
        stopped.cancel()
        #expect(await stopped.value.isError)
        #expect(model.nested.record(toolUse: "o4")?.state == .expired && model.nested.openOffers.isEmpty)
        await model.services.pool.shutdownAll()
    }

    @Test func dontAskAgainAnswersThisOfferAndLaterOnes() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        func offer(_ id: String) -> Task<(text: String, isError: Bool), Never> {
            Task { await model.nestedWork.startSessionCall(parent, call(["initiation": "offer", "title": "License"], id)) }
        }
        let first = offer("o1")
        try await eventually("the card") { model.nested.openOffer(of: parent) != nil }
        model.nestedWork.alwaysAnswerOffers(try #require(model.nested.openOffer(of: parent)).id, .newSession)
        #expect(await first.value.text.contains("chose New session"))

        // No card: straight to the brief, which starts it.
        #expect(await offer("o2").value.text.hasPrefix("No card was shown"))
        let r = try #require(model.nested.record(toolUse: "o2"))
        #expect(r.state == .accepted && model.nested.openOffers.isEmpty && launcher.sessions == [parent])
        #expect(await !model.nestedWork.startSessionCall(parent, call(["proposal_id": .string(r.id), "prompt": "Add it.", "background": .string(background)], "o3")).isError)
        #expect(launcher.sessions.count == 2)

        model.defaults.set(NestedOfferPolicy.here.rawValue, forKey: NestedOfferPolicy.key)
        #expect(await offer("o4").value.text.contains("Do the task in this session now"))
        #expect(model.nested.record(toolUse: "o4")?.state == .here)

        // Claude's own ideas still show their card.
        _ = await model.nestedWork.startSessionCall(parent, call(brief("own_initiative", "Parser docs"), "s1"))
        #expect(model.nested.record(toolUse: "s1")?.state == .open)
        await model.services.pool.shutdownAll()
    }

    private let handOff: [String: JSONValue] = ["title": "Parser fix", "remaining_plan": "Fix `parse()`, then run the tests."]

    @Test func aTaskInProgressMovesToAFork() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(await model.nestedWork.handOffCall(parent, call(["title": "Parser fix"])).isError)
        let answer = await model.nestedWork.handOffCall(parent, call(handOff))
        #expect(!answer.isError && answer.text.hasPrefix("Moved: [Parser fix](#session-"), "\(answer.text)")
        let r = try #require(model.nested.record(toolUse: "t1"))
        let child = try #require(r.child)
        #expect(launcher.launch(child) == .fork(child, from: parent, at: nil))
        #expect(model.cwd(of: child) == model.cwd(of: parent) && model.selectedSessionID == parent)
        let sent = try #require(launcher.prompts(child).first)
        #expect(sent.contains("is a fork of another one") && sent.hasSuffix("Fix `parse()`, then run the tests."))
        #expect(NestedBrief(try #require(model.runtime(for: child)?.pendingPrompt))?.background == "")
        #expect(NestedCard(r, toolUse: "t1", offerOpen: false, parentWorks: true).look == .child)
        // It reports back like any nested Session.
        endTurn(launcher, parent)
        endTurn(launcher, child, "Parser fixed")
        try await eventually("the parent hears of it") { launcher.prompts(parent).count == 2 }
        #expect(launcher.prompts(parent)[1].contains("Parser fixed"))
        await model.services.pool.shutdownAll()
    }

    @Test func aMovedTaskThatWaitsIsCutAtItsCall() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let file = try #require(model.transcriptURL(of: parent))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try [#"{"type":"assistant","uuid":"u1","message":{"role":"assistant","content":[{"type":"tool_use","id":"t9","name":"hand_off","input":{}}]}}"#,
             #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t9","content":"Moved"}]}}"#,
             #"{"type":"assistant","uuid":"u3","message":{"role":"assistant","content":[{"type":"text","text":"The answer"}]}}"#]
            .joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        model.services.pool.policy.maxRunning = 1
        let answer = await model.nestedWork.handOffCall(parent, call(handOff, "t9"))
        #expect(!answer.isError && answer.text.contains("not running yet"))
        #expect(launcher.sessions == [parent])
        endTurn(launcher, parent)
        try await eventually("it starts") { model.nested.record(toolUse: "t9")?.state == .started }
        let child = try #require(model.nested.record(toolUse: "t9")?.child)
        #expect(launcher.launch(child) == .fork(child, from: parent, at: "u1"))
        await model.services.pool.shutdownAll()
    }

    @Test func aForkNeedsNoBackgroundAndKeepsTheModel() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let answer = await model.nestedWork.startSessionCall(parent, call(["initiation": "user_asked", "title": "Docs", "prompt": "Write them.",
                                                               "context": "fork", "model": "haiku", "effort": "low"]))
        #expect(!answer.isError, "\(answer.text)")
        let r = try #require(model.nested.record(toolUse: "t1"))
        #expect(r.fork && r.model == nil && r.effort == nil)
        #expect(launcher.launch(try #require(r.child)) == .fork(try #require(r.child), from: parent, at: nil))
        #expect(try model.store.nestedSessions().first?.fork == true)
        await model.services.pool.shutdownAll()
    }

    @Test func aBusyPoolMakesAChildWait() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        model.services.pool.policy.maxRunning = 2
        #expect(await !model.nestedWork.startSessionCall(parent, call(brief("user_asked", "One"), "a")).isError)
        let second = await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "Two"), "b"))
        #expect(second.text.hasPrefix("Not running yet"))
        #expect(model.nested.record(toolUse: "b")?.state == .waiting && launcher.sessions.count == 2)
        endTurn(launcher, try #require(model.nested.record(toolUse: "a")?.child))
        try await eventually("the second starts") { model.nested.record(toolUse: "b")?.state == .started }
        #expect(launcher.sessions.count == 3)
        // The first one's report waits for the second: nobody wakes the parent while a child works.
        endTurn(launcher, parent)
        try await eventually("the parent's turn is over") { model.runtime(for: parent)?.isTurnActive == false }
        await model.nestedWork.settle()
        #expect(launcher.prompts(parent).count == 1)
        await model.services.pool.shutdownAll()
    }

    @Test func aStoppedChildWakesNobody() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        _ = await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "Docs")))
        let child = try #require(model.nested.record(toolUse: "t1")?.child)
        endTurn(launcher, parent)
        await model.runtime(for: child)?.interrupt()
        endTurn(launcher, child, "")
        try await eventually("a note") { model.nested.notes.count == 1 }
        await model.nestedWork.settle()
        #expect(model.nested.notes.first?.text.contains("stopped by the user") == true)
        #expect(launcher.prompts(parent).count == 1)
        await model.services.pool.shutdownAll()
    }

    @Test func callsThatBreakTheRulesAreRefused() async throws {
        let (model, launcher, parent, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        model.harnesses.claude.modeWanted[parent] = .acceptEdits
        #expect(await model.nestedWork.startSessionCall(parent, call(["initiation": "user_asked", "title": "X", "background": .string(background)])).isError)
        #expect(await model.nestedWork.startSessionCall(parent, call(["initiation": "user_asked", "title": "X", "prompt": "Y", "background": "short"])).isError)
        #expect(await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "X", ["permission_mode": "bypassPermissions"]))).text.contains("looser"))
        // Not a git repository: it can't start in a worktree, and the card stays with the reason.
        let failed = await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "X", ["use_worktree": true]), "w"))
        #expect(failed.isError)
        #expect(model.nested.record(toolUse: "w")?.state == .open && model.nested.record(toolUse: "w")?.problem != nil)
        for i in 0..<3 { #expect(await !model.nestedWork.startSessionCall(parent, call(brief("own_initiative", "S\(i)"), "s\(i)")).isError) }
        #expect(await model.nestedWork.startSessionCall(parent, call(brief("own_initiative", "S3"), "s3")).text.hasPrefix("Not shown"))
        #expect(launcher.sessions == [parent])
        await model.services.pool.shutdownAll()
    }

    @Test func claudePicksOnlyACheaperModel() {
        #expect(NestedSessionCoordinator.modelRank("claude-haiku-5-5") < NestedSessionCoordinator.modelRank("opus"))
        #expect(NestedSessionCoordinator.modelRank("something-new") > NestedSessionCoordinator.modelRank("claude-opus-5-6"))
        #expect(NestedSessionCoordinator.handle("Añadir docs, and then the many tests") == "anadir-docs-and-then-the")
        #expect(NestedSessionCoordinator.handle("…") == "session")
    }

    @Test func cardsSurviveARestartAndOffersDoNot() throws {
        let store = try SessionIndexStore()
        let now = Date()
        func r(_ id: String, _ state: NestedSessionRecord.State, prompt: String? = "Do", age: TimeInterval = 0) throws {
            var r = NestedSessionRecord(id: id, parentId: "p", toolUseId: "t-\(id)", kind: .suggestion, state: state, title: id, name: id,
                                        prompt: prompt, createdAt: now.addingTimeInterval(-age))
            if state == .started { r.childId = "c-\(id)" }
            try store.save(r)
        }
        try r("card", .open); try r("old", .open, age: 8 * 24 * 3600); try r("offer", .open, prompt: nil)
        try r("queued", .waiting); try r("child", .started)
        let nested = NestedSessionsModel(store: store, now: now)
        #expect(nested.records.mapValues(\.state) == ["card": .open, "old": .expired, "offer": .expired, "queued": .open, "child": .started])
        #expect(nested.parents == ["c-child": "p"])
        #expect(nested.record(toolUse: "t-card")?.title == "card")
    }

    /// A parent whose turn is over, and its child at work.
    private func makeFamily() async throws -> (AppModel, ManyLauncher, SessionID, SessionID, URL) {
        let (model, launcher, parent, support) = try await makeModel()
        _ = await model.nestedWork.startSessionCall(parent, call(brief("user_asked", "Parser docs", ["name": "docs"])))
        let child = try #require(model.nested.record(toolUse: "t1")?.child)
        endTurn(launcher, parent)
        try await eventually("the parent idles") { !model.attention.isTurnLive(parent) }
        return (model, launcher, parent, child, support)
    }

    @Test func aChildsRequestCanBeAnsweredInItsParent() async throws {
        let (model, launcher, parent, child, support) = try await makeFamily()
        defer { try? FileManager.default.removeItem(at: support) }
        #expect(model.nestedWork.nestedRequest(of: parent) == nil)
        launcher.connection(child)?.emit(#"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"make docs"},"tool_use_id":"b1"}}"#)
        try await eventually("the request") { model.nestedWork.nestedRequest(of: parent) != nil }
        let asked = try #require(model.nestedWork.nestedRequest(of: parent))
        #expect(asked.child == child && asked.title == "Parser docs")
        #expect(model.attention.state(of: child) == .needsYou && model.attention.state(of: parent) != .needsYou)  // counted once
        #expect(model.nestedWork.nestedRequest(of: child) == nil)
        guard case .request(let request) = asked.waiting else { Issue.record("not a request"); return }
        await asked.runtime.respond(request, .allow(request))
        #expect(model.nestedWork.nestedRequest(of: parent) == nil)
        #expect(launcher.connection(child)?.written.last?.contains("\"behavior\":\"allow\"") == true)
        #expect(launcher.prompts(parent).count == 1)
        await model.services.pool.shutdownAll()
    }

    @Test func aMessageWaitsForABusyChildAndItsReportComesOnce() async throws {
        let (model, launcher, parent, child, support) = try await makeFamily()
        defer { try? FileManager.default.removeItem(at: support) }
        func message(_ to: String, _ text: String) async -> (text: String, isError: Bool) {
            await model.nestedWork.messageSessionCall(parent, call(["session": .string(to), "message": .string(text)], "m"))
        }
        #expect(await message("nobody", "Hi").isError)
        #expect(await message("docs", " ").isError)
        let queued = await message("docs", "Use Google style.")
        #expect(!queued.isError && queued.text.hasPrefix("Queued"))
        #expect(launcher.prompts(child).count == 1)

        endTurn(launcher, child, "First report")
        try await eventually("the message") { launcher.prompts(child).count == 2 }
        let got = launcher.prompts(child)[1]
        #expect(got.hasPrefix("<system-reminder>") && got.contains("not by the user"))
        #expect(got.hasSuffix(NestedMessage(from: model.title(of: parent), body: "Use Google style.").text))
        #expect(launcher.prompts(parent).count == 1)  // the child still works: the first report waits

        endTurn(launcher, child, "Second report")
        try await eventually("the reports") { launcher.prompts(parent).count == 2 }
        #expect(launcher.prompts(parent)[1].contains("First report") && launcher.prompts(parent)[1].contains("Second report"))

        // Idle: it goes at once, by link too.
        endTurn(launcher, parent)
        try await eventually("the parent idles") { !model.attention.isTurnLive(parent) }
        #expect(await message("[Parser docs](#session-\(child.rawValue))", "One more thing.").text.hasPrefix("Sent"))
        #expect(launcher.prompts(child).count == 3 && model.nested.notes.isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// The parent's process is on its way for a child's report when the user writes: the report goes once, in front of one of the two.
    @Test func aReportGoesOnceWhenTheUserWritesMeanwhile() async throws {
        let (model, launcher, parent, child, support) = try await makeFamily()
        defer { try? FileManager.default.removeItem(at: support) }
        await model.runtime(for: parent)?.runner.shutdown()
        await model.services.pool.remove(parent)
        launcher.held.withLock { $0 = true }
        endTurn(launcher, child, "The one report")
        try await eventually("the parent starts") { launcher.sessions.filter { $0 == parent }.count == 2 }
        let sending = Task { await model.prompts.send("And the tests?", to: parent) }
        for _ in 0..<50 { await Task.yield() }
        launcher.held.withLock { $0 = false }
        #expect(await sending.value)
        try await eventually("the note is delivered") { model.nested.notes.isEmpty }
        let sent = launcher.prompts(parent)
        #expect(sent.filter { $0.contains("The one report") }.count == 1 && sent.last?.hasSuffix("And the tests?") == true, "\(sent)")
        await model.services.pool.shutdownAll()
    }
}
