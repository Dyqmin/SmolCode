import AppCore
import Foundation
import Runners
import TestFixtures
import Testing
@testable import AppUI

/// Per-folder switches (ADR 0135) and the shared, saved status (ADR 0133) of Connectors. No process is started.
@MainActor
struct ConnectorDefaultsTests {
    private func model() throws -> (AppModel, URL, () -> Void) {
        let root = FileManager.default.temporaryDirectory.appending(path: "connectors-\(UUID().uuidString)")
        let folder = root.appending(path: "repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var paths = AppPaths.standard
        paths.support = root.appending(path: "Support")
        paths.claudeProjects = root.appending(path: ".claude/projects")  // so `.claude.json` is read from root, not ~
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        return (model, folder, { try? FileManager.default.removeItem(at: root) })
    }

    @Test func everySessionInAFolderSharesItsSwitches() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let other = folder.deletingLastPathComponent().appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        model.newSession(in: folder)
        let first = try #require(model.selectedSessionID)
        model.newSession(in: folder)
        let second = try #require(model.selectedSessionID)
        model.newSession(in: other)
        let elsewhere = try #require(model.selectedSessionID)
        #expect(model.mcpSelection(for: first) == .all)

        await model.setMCPSelection(.excluding(["claude.ai Slack"]), for: first)
        #expect(model.mcpSelection(for: second) == .excluding(["claude.ai Slack"]))
        #expect(model.mcpSelection(for: elsewhere) == .all)

        model.newSession(in: folder)
        let later = try #require(model.selectedSessionID)
        #expect(model.mcpSelection(for: later) == .excluding(["claude.ai Slack"]))

        await model.setMCPSelection(.all, for: second)
        #expect(model.mcpSelection(for: first) == .all)
    }

    @Test func theAccountsSharedStatusFillsOtherFoldersAndIsSaved() throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let other = folder.deletingLastPathComponent().appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        model.newSession(in: folder)
        let a = try #require(model.selectedSessionID)
        model.newSession(in: other)
        let b = try #require(model.selectedSessionID)

        model.recordMCPStatus([
            MCPServerStatus(name: "local-db", state: .connected, origin: .config),
            MCPServerStatus(name: "claude.ai Atlassian", state: .connected, origin: .claudeAI, tools: [MCPTool(name: "x")]),
        ], for: a)
        let shared = try #require(model.mcpStatus(for: b))
        #expect(shared.servers.map(\.name) == ["claude.ai Atlassian"] && !shared.coversFolder)
        #expect(model.mcpStatus(for: a)?.coversFolder == true)

        // A relaunch reads it back.
        model.mcpStatuses = [:]
        model.mcpAccountStatuses = [:]
        model.loadMCPStatuses()
        #expect(model.mcpStatus(for: a)?.servers.count == 2)
    }

    /// Claude's switches, permissions and statuses are found again under the keys they were stored with (ADR 0229).
    @Test func claudesStoredKeysStayAsTheyWere() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        let key = "1:" + folder.standardizedFileURL.path
        #expect(model.mcpKey(id) == key)
        await model.setMCPSelection(.excluding(["db"]), for: id)
        await model.setMCPToolPolicy(.block, server: "claude.ai Slack", tools: ["send"], for: id)
        await model.setMCPToolPolicy(.allow, server: "db", tools: ["read"], for: id)
        model.recordMCPStatus([MCPServerStatus(name: "broken", state: .failed, origin: .plugin)], for: id)
        #expect(Array(model.mcpFolderSelections.keys) == [key] && Array(model.mcpStatuses.keys) == [key] && Array(model.mcpAccountStatuses.keys) == ["1"])
        #expect(model.mcpToolPolicyStore == ["1|claude.ai Slack|send": "block", "1|db|read": "allow"])
        #expect(ClaudeConnectors.arguments(model.connectorChoice(for: id), appTools: AppToolRegistry(servers: [])) == [
            "--disallowedTools=mcp__db,mcp__broken,mcp__claude_ai_Slack__send", "--allowedTools=mcp__db__read"])
        #expect(ClaudeConnectors.arguments(ConnectorChoice(selection: .none, known: model.connectorChoice(for: id).known), appTools: AppToolRegistry(servers: []))
            == MCPSelection.none.strictArguments)
    }
}
