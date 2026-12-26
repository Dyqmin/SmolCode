import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI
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
        #expect(!model.canFork(id) && !model.canRewind(id) && !model.canUseRemoteControl(id) && !model.canStartSideChat)
        #expect(model.mcpFolder(id) == nil)
        await #expect(throws: LaunchError.self) { try await model.ensureRuntime(id) }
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
