import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI
import ReadModel
import Runners

/// Codex Sessions in the app (ADR 0213). Nothing is launched.
@MainActor
struct CodexSessionTests {
    private func makeModel() throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-app-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "codex/sessions/2026/12/26"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        return (try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults()), root)
    }

    @Test func theHarnessIsPickedBeforeTheFirstPromptAndRemembered() throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = model.startNewSession(folder: root)
        #expect(!model.isCodex(first))
        model.setDraftHarness(.codex, for: first)
        #expect(model.isCodex(first) && model.canPickHarness(first))
        let second = model.startNewSession(folder: root)
        #expect(model.isCodex(second))
        model.setDraftHarness(.claudeCode, for: second)
        #expect(!model.isCodex(second))
        // Fixed once the first prompt is on its way.
        model.commitDraft(first)
        model.setDraftHarness(.claudeCode, for: first)
        #expect(model.isCodex(first) && !model.canPickHarness(first))
    }

    @Test func codexPicksAreItsOwnAndBypassStaysInItsSession() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.setMode(.acceptEdits, for: model.startNewSession(folder: root))
        let first = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: first)
        #expect(model.currentMode(first) == .manual)
        #expect(model.codexTurnSettings(first) == CodexTurnSettings())
        await model.cycleMode(for: first)
        #expect(model.currentMode(first) == .auto)
        await model.cycleMode(for: first)
        #expect(model.currentMode(first) == .manual)  // never into Bypass
        await model.setMode(.auto, for: first)
        await model.setMode(.bypass, for: first)
        #expect(model.codexTurnSettings(first).mode == .bypass)
        let second = model.startNewSession(folder: root)
        #expect(model.currentMode(second) == .auto)
        model.setDraftHarness(.claudeCode, for: second)
        #expect(model.currentMode(second) == .acceptEdits)
    }

    @Test func anEffortTheModelLacksFallsBackToItsDefault() throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        func offered(_ id: String, _ efforts: [String]) -> CodexCatalog.Model {
            .init(id: id, name: id.uppercased(), summary: "", efforts: efforts.map { .init(id: $0, summary: "") }, defaultEffort: "low")
        }
        model.storeCodexCatalog(CodexCatalog(models: [offered("big", ["low", "ultra"]), offered("small", ["low", "high"])],
                                             configModel: "small", configEffort: "high"))
        let id = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: id)
        #expect(model.currentModelName(id) == "SMALL" && model.codexEffort(id)?.id == "high")
        #expect(model.codexTurnSettings(id).model == nil)  // shown, but left to Codex's config
        model.pickForCodex(id) { $0.model = "big"; $0.effort = "ultra" }
        #expect(model.codexTurnSettings(id) == CodexTurnSettings(model: "big", effort: "ultra"))
        #expect(model.codexEffort(id)?.name == "Ultra")
        let menu = model.modelMenu(id)
        #expect(menu.main.filter(\.isCurrent).map(\.id) == ["big"] && menu.efforts.map(\.name) == ["Low", "Ultra"])
        #expect(menu.effort?.id == "ultra")
        model.pickForCodex(id) { $0.model = "small" }
        #expect(model.codexTurnSettings(id).effort == "low")
    }

    @Test func anIndexedCodexSessionOpensAndNeverRunsWithClaude() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = CodexIndexSample.thread
        try CodexIndexSample.text.write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"),
                                        atomically: true, encoding: .utf8)
        try model.store.noteThread(thread, of: SessionID("ours"), harness: .codex)
        await model.indexInBackground()
        let id = SessionID("ours")
        #expect(model.harness(of: id) == .codex)
        model.select(id)
        #expect(model.isCodex(id))
        #expect(model.codexSessions[id]?.threadID == thread)
        #expect(model.transcript?.sessionID == id)
        #expect(model.canFork(id) && !model.canRewind(id) && !model.canUseRemoteControl(id) && model.canStartSideChat)
        #expect(model.mcpFolder(id) == nil)
        await #expect(throws: LaunchError.self) { try await model.ensureRuntime(id) }
    }

    /// Two turns; the second has a message sent while it ran.
    private func forkable() async throws -> (AppModel, FakeCodex, SessionID, URL) {
        let (model, root) = try makeModel()
        let codex = FakeCodex(), thread = CodexIndexSample.thread, id = SessionID(thread)
        model.codexLauncher = codex
        func event(_ json: String) -> String { #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"event_msg","payload":\#(json)}"# + "\n" }
        func item(_ turn: String, _ type: String, _ item: String, _ text: String) -> String {
            event(#"{"type":"item_completed","thread_id":"\#(thread)","turn_id":"\#(turn)","item":{"type":"\#(type)","id":"\#(item)","content":[{"type":"text","text":"\#(text)"}]}}"#)
        }
        let first = item("t1", "UserMessage", "p1", "One") + item("t1", "AgentMessage", "m1", "First") + event(#"{"type":"task_complete","turn_id":"t1"}"#)
        let second = item("t2", "UserMessage", "p2", "Two") + item("t2", "AgentMessage", "m2", "Second") + item("t2", "UserMessage", "p3", "Three")
            + item("t2", "AgentMessage", "m3", "Third") + event(#"{"type":"task_complete","turn_id":"t2"}"#)
        let meta = #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"\#(root.path)","source":"vscode"}}"# + "\n"
        try (meta + first + second).write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        model.select(id)
        return (model, codex, id, root)
    }

    @Test func aForkKeepsWholeTurnsAndStartsWithItsFirstPrompt() async throws {
        let (model, codex, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        model.pickForCodex(parent) { $0.mode = .bypass; $0.model = "big"; $0.effort = "high" }
        await model.forkCodex(parent, at: "m1", draft: "Two", images: [])
        let fork = try #require(model.selectedSessionID)
        #expect(fork != parent && model.isCodex(fork) && codex.sessions.isEmpty && model.composerPrefill == "Two")
        #expect(model.transcript?.preview == .init(parent: parent, through: "m1"))
        #expect(model.currentMode(fork) == .manual)
        await model.transcript?.refresh()
        #expect(model.transcript?.rows.count(where: \.isPromptLike) == 1)

        await model.send("Two, but better")
        let sent = try #require(codex.sent(fork, "thread/fork").first)
        #expect(sent["threadId"]?.stringValue == parent.rawValue && sent["lastTurnId"] == "t1" && sent["dynamicTools"] == nil)
        #expect(codex.sent(fork, "thread/start").isEmpty)
        let turn = try #require(codex.sent(fork, "turn/start").first)
        #expect(turn["threadId"]?.stringValue == "thread-\(fork.rawValue)" && turn["model"] == "big" && turn["effort"] == "high")
        #expect(model.codexSessions[fork]?.threadID == "thread-\(fork.rawValue)")
        #expect(model.transcript?.preview != nil)  // until its own file is read
        await model.services.pool.shutdownAll()
    }

    @Test func aForkOfTheWholeSessionEndsWithItsLastTurn() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.forkCodex(parent, at: nil, draft: nil, images: [])
        let fork = try #require(model.selectedSessionID)
        #expect(model.codexSessions[fork]?.forkTurn == "t2" && model.transcript?.preview?.through == "m3")
    }

    /// A side chat is a fork as far as the conversation is (no last turn), on the Session's own settings, and isn't filed (ADR 0220).
    @Test func aSideChatForksTheConversationAsItIs() async throws {
        let (model, codex, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        model.pickForCodex(parent) { $0.mode = .auto; $0.model = "big"; $0.effort = "high" }
        await model.askSideChat("Why?")
        let side = try #require(codex.sessions.first)
        #expect(side != parent && model.selectedSessionID == parent && model.isSideChat(side) && model.nestedTools(for: side) == nil)
        let fork = try #require(codex.sent(side, "thread/fork").first)
        #expect(fork["threadId"]?.stringValue == parent.rawValue && fork["lastTurnId"] == nil)
        let turn = try #require(codex.sent(side, "turn/start").first)
        #expect(turn["model"] == "big" && turn["effort"] == "high" && turn["approvalsReviewer"] == "auto_review")
        #expect(codex.prompts(side) == [SideChatMarker.reminder + "Why?"])
        #expect(codex.sent(side, "thread/name/set").first?["name"] == "btw: Why?")
        #expect(model.selectedSideChats.map(\.question) == ["Why?"] && model.openSideChat == side)
        #expect(try model.store.assignment(of: side) == nil)
        await model.services.pool.shutdownAll()
    }

    /// Codex can't cut a turn in two: the fork would have what the user wrote later.
    @Test func aForkInsideATurnIsRefused() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.forkCodex(parent, at: "m2", draft: nil, images: [])
        #expect(model.selectedSessionID == parent && model.processStatus?.contains("between turns") == true)
        await model.forkCodex(parent, at: "m3", draft: nil, images: [])
        #expect(model.selectedSessionID != parent)
    }

    /// From the first message there's nothing to keep: a new Session, with the parent's agent and not the one picked last.
    @Test func aForkFromTheFirstMessageIsANewSessionOfTheSameAgent() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(model.newSessionHarness == .claudeCode)
        model.forkSession(parent, draft: "One")
        let new = try #require(model.selectedSessionID)
        #expect(new != parent && model.isCodex(new) && model.drafts[new] != nil && model.newSessionHarness == .claudeCode)
    }

    /// Codex's file doesn't say which branch it works on, so `get_status` looks (ADR 0217). No `origin`: GitHub isn't asked.
    @Test func getStatusNotesTheBranchCheckedOut() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "repo"), thread = CodexIndexSample.thread, id = SessionID(thread)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/feature/x\n".write(to: repo.appending(path: ".git/HEAD"), atomically: true, encoding: .utf8)
        try CodexIndexSample.text.replacing("/Users/test/repo", with: repo.path)
            .write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        model.select(id)
        #expect(await model.pullRequestReport(id).contains("\"bound\" : false"))
        #expect(try model.store.session(id)?.branchList == ["feature/x"])
    }
}

enum CodexIndexSample {
    static let thread = "01a2b230-4836-7410-99df-429e538d9977"
    static let text = """
        {"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\(thread)","cwd":"/Users/test/repo","source":"vscode"}}
        {"timestamp":"2026-12-26T10:00:01.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"p","content":[{"type":"text","text":"Hi"}]}}}

        """
}
