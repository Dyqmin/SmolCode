import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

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
        #expect(model.isCodex(first))
        let second = model.startNewSession(folder: root)
        #expect(model.isCodex(second))
        model.setDraftHarness(.claudeCode, for: second)
        #expect(!model.isCodex(second))
        // Fixed once the first prompt is on its way.
        model.commitDraft(first)
        model.setDraftHarness(.claudeCode, for: first)
        #expect(model.isCodex(first))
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
}

enum CodexIndexSample {
    static let thread = "01a2b230-4836-7410-99df-429e538d9977"
    static let text = """
        {"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\(thread)","cwd":"/Users/test/repo","source":"vscode"}}
        {"timestamp":"2026-12-26T10:00:01.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"p","content":[{"type":"text","text":"Hi"}]}}}

        """
}
