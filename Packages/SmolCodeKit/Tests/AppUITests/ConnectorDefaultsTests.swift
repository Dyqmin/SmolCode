import AppCore
import Foundation
import Runners
import Synchronization
import TestFixtures
import Testing
@testable import AppUI

/// A Codex that starts once it's let.
private final class HeldCodex: CodexLaunching {
    let isAsked = Mutex(false), isHeld = Mutex(true)
    private let codex = FakeCodex()

    func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection {
        isAsked.withLock { $0 = true }
        while isHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
        return try await codex.launch(session: session, cwd: cwd)
    }
}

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

    private func place(_ id: SessionID, in model: AppModel) throws -> ConnectorPlace { try #require(model.connectorPlace(of: id)) }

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
        #expect(try model.connectors.selection(at: place(first, in: model)) == .all)

        await model.connectors.select(.excluding(["claude.ai Slack"]), at: try place(first, in: model))
        #expect(try model.connectors.selection(at: place(second, in: model)) == .excluding(["claude.ai Slack"]))
        #expect(try model.connectors.selection(at: place(elsewhere, in: model)) == .all)

        model.newSession(in: folder)
        let later = try #require(model.selectedSessionID)
        #expect(try model.connectors.selection(at: place(later, in: model)) == .excluding(["claude.ai Slack"]))

        await model.connectors.select(.all, at: try place(second, in: model))
        #expect(try model.connectors.selection(at: place(first, in: model)) == .all)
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

        model.connectors.record([
            MCPServerStatus(name: "local-db", state: .connected, origin: .config),
            MCPServerStatus(name: "claude.ai Atlassian", state: .connected, origin: .claudeAI, tools: [MCPTool(name: "x")]),
        ], at: try place(a, in: model))
        let shared = try #require(model.connectors.status(at: try place(b, in: model)))
        #expect(shared.servers.map(\.name) == ["claude.ai Atlassian"] && !shared.coversFolder)
        #expect(try model.connectors.status(at: place(a, in: model))?.coversFolder == true)

        // A relaunch reads it back.
        let relaunched = ConnectorStore(defaults: MemoryDefaults(), support: model.paths.support, readsStatuses: true)
        #expect(try relaunched.status(at: place(a, in: model))?.servers.count == 2)
    }

    /// Claude's switches, permissions and statuses are found again under the keys they were stored with (ADR 0229).
    @Test func claudesStoredKeysStayAsTheyWere() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        let key = "1:" + folder.standardizedFileURL.path
        #expect(model.connectorPlace(of: id)?.key == key)
        await model.connectors.select(.excluding(["db"]), at: try place(id, in: model))
        await model.connectors.setPolicy(.block, server: "claude.ai Slack", tools: ["send"], at: try place(id, in: model))
        await model.connectors.setPolicy(.allow, server: "db", tools: ["read"], at: try place(id, in: model))
        model.connectors.record([MCPServerStatus(name: "broken", state: .failed, origin: .plugin)], at: try place(id, in: model))
        #expect(Array(model.connectors.selections.keys) == [key] && Array(model.connectors.statuses.keys) == [key] && Array(model.connectors.accountStatuses.keys) == ["1"])
        #expect(model.connectors.policies == ["1|claude.ai Slack|send": "block", "1|db|read": "allow"])
        #expect(ClaudeConnectors.arguments(model.connectorChoice(for: id), appTools: AppToolRegistry(servers: [])) == [
            "--disallowedTools=mcp__db,mcp__broken,mcp__claude_ai_Slack__send", "--allowedTools=mcp__db__read"])
        #expect(ClaudeConnectors.arguments(ConnectorChoice(selection: .none, known: model.connectorChoice(for: id).known), appTools: AppToolRegistry(servers: []))
            == MCPSelection.none.strictArguments)
    }

    /// The same folder and server names, but nothing of one harness reaches the other (ADR 0229).
    @Test func eachHarnessKeepsItsOwn() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        model.newSession(in: folder)
        let claude = try #require(model.selectedSessionID)
        model.newSession(in: folder)
        let codex = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: codex)
        #expect(model.connectorPlace(of: codex)?.key == "codex:default:" + folder.standardizedFileURL.path)
        await model.connectors.select(.excluding(["db"]), at: try place(codex, in: model))
        await model.connectors.setPolicy(.block, server: "db", tools: ["drop|all"], at: try place(codex, in: model))
        model.connectors.record([MCPServerStatus(name: "plug", state: .connected, origin: .plugin, pluginID: "demo@market")], at: try place(codex, in: model))
        #expect(try model.connectors.selection(at: place(claude, in: model)) == .all && model.connectors.policy("db", "drop|all", at: place(claude, in: model)) == .ask && model.connectors.status(at: place(claude, in: model)) == nil)
        #expect(CodexConnectors.rules(model.connectorChoice(for: codex))
            == CodexConnectorRules(selection: .excluding(["db"]), tools: ["db": ["drop|all": .block]], plugins: ["plug": "demo@market"]))
        let relaunched = ConnectorStore(defaults: MemoryDefaults(), support: model.paths.support, readsStatuses: true)
        #expect(try relaunched.status(at: place(codex, in: model))?.servers.first?.pluginID == "demo@market")
    }

    /// A running thread doesn't say what it was told to leave out; without it, it couldn't be allowed again.
    @Test func whatACodexThreadLeavesOutStaysAsItWasSeen() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: id)
        let read = MCPTool(name: "read", readOnly: true), send = MCPTool(name: "send", description: "Sends")
        model.connectors.record([MCPServerStatus(name: "db", state: .connected, origin: .config, tools: [read]),
                               MCPServerStatus(name: "mail", state: .connected, origin: .config, tools: [read, send])], at: try place(id, in: model))
        await model.connectors.select(.excluding(["db"]), at: try place(id, in: model))
        await model.connectors.setPolicy(.block, server: "mail", tools: ["send", "unseen"], at: try place(id, in: model))
        model.connectors.record([MCPServerStatus(name: "db", state: .disabled, origin: .config),
                               MCPServerStatus(name: "mail", state: .connected, origin: .config, tools: [read])], at: try place(id, in: model))
        let status = try #require(model.connectors.status(at: try place(id, in: model)))
        #expect(status.status("db")?.state == .connected && status.status("db")?.tools == [read])
        #expect(status.status("mail")?.tools == [read, send, MCPTool(name: "unseen")])
        // Disabled in Codex's own config, not here.
        await model.connectors.select(.all, at: try place(id, in: model))
        model.connectors.record([MCPServerStatus(name: "db", state: .disabled, origin: .config)], at: try place(id, in: model))
        #expect(try model.connectors.status(at: place(id, in: model))?.status("db")?.state == .disabled)
    }

    /// Refresh without a running Session starts a process, and ends it.
    @Test func aRefreshLeavesNoProcessBehind() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: id)
        await model.connectors.check(try place(id, in: model))
        #expect(codex.sessions.count == 1 && codex.sessions.first.flatMap { codex.connection($0) }?.terminated == true)
        #expect(try model.connectors.status(at: place(id, in: model)) != nil && model.connectors.helpers.isEmpty && model.connectors.checking.isEmpty)
    }

    /// The user changes the new Session's folder or agent while its servers are being asked about: the answer stays with the folder and Account
    /// that were asked.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aCheckIsKeptWhereItWasAskedFor(otherAgent: Bool) async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let other = folder.deletingLastPathComponent().appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let codex = HeldCodex()
        model.harnesses.codex.launcher = codex
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: id)
        let asked = try #require(model.connectorPlace(of: id)?.key)
        let here = try place(id, in: model), check = Task { await model.connectors.check(here) }
        while !codex.isAsked.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }
        if otherAgent { model.setDraftHarness(.claudeCode, for: id) } else { model.setDraftFolder(other, for: id) }
        #expect(model.connectorPlace(of: id)?.key != asked)
        codex.isHeld.withLock { $0 = false }
        await check.value
        #expect(Array(model.connectors.statuses.keys) == [asked] && Array(model.connectors.accountStatuses.keys) == ["codex:default"])
        #expect(model.connectors.helpers.isEmpty && model.connectors.checking.isEmpty)
    }

    /// A server the Session was started without is gone from the config: its Codex can't tell a status any more. An idle one is stopped and a
    /// helper asked; another failure stops nothing.
    @Test(arguments: [("failed to reload config: invalid transport in `mcp_servers.x`", true), ("boom", false)])
    func aRefreshGetsPastARemovedServer(message: String, restarts: Bool) async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        codex.errors.withLock { $0 = ["mcpServerStatus/list": message] }
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: id)
        let runner = try await model.processes.start(id).runner
        codex.errors.withLock { $0 = [:] }
        model.processStatus = "Couldn't refresh: the last try"
        await model.connectors.check(try place(id, in: model))
        #expect(model.processStatus?.contains("last try") != true)
        #expect(runner.isProcessRunning != restarts)
        #expect(try (model.connectors.status(at: place(id, in: model)) != nil) == restarts && (model.processStatus?.contains("boom") == true) != restarts)
        #expect(model.connectors.helpers.isEmpty && model.connectors.checking.isEmpty)
    }

    /// Looking starts nothing; an added server reaches the running Session, and one that can't take a change restarts.
    @Test func aCodexServerIsAddedWhileASessionRuns() async throws {
        let (model, folder, cleanup) = try model()
        defer { cleanup() }
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        model.newSession(in: folder)
        let id = try #require(model.selectedSessionID)
        model.setDraftHarness(.codex, for: id)
        let here = try place(id, in: model)
        await model.connectors.refreshIfRunning(here)
        _ = (model.connectors.rows(at: here), model.connectors.summary(at: here), model.connectors.state(of: MCPRow(name: "db"), at: here))
        #expect(codex.sessions.isEmpty)

        model.connectors.record([MCPServerStatus(name: "db", state: .connected, origin: .config, scope: "user"),
                               MCPServerStatus(name: "plug", state: .connected, origin: .plugin, pluginID: "p@m")], at: try place(id, in: model))
        await model.connectors.select(.excluding(["db"]), at: try place(id, in: model))
        let runner = try #require(try await model.processes.start(id).runner as? CodexRunner)
        #expect(runner.connectorRules() == CodexConnectorRules(selection: .excluding(["db"]), plugins: ["plug": "p@m"]))

        let add = MCPConfigCommand.add(name: "new", config: ["type": "stdio", "command": "x"], scope: .user)
        #expect(await model.changeConnectors(add, for: id) == nil)
        #expect(try model.connectors.status(at: place(id, in: model))?.status("new")?.state == .other("Not checked yet") && codex.sent(id, "config/mcpServer/reload").count == 1)
        #expect(await model.changeConnectors(add, for: id) == "There's already a server named new.")
        #expect(await model.changeConnectors(.remove(name: "db", scope: .user), for: id) == "db isn't in your own config.")
        // With everything off a reload would show it the new server.
        #expect(runner.isProcessRunning)
        await model.connectors.select(.none, at: try place(id, in: model))
        _ = try await model.processes.start(id)
        #expect(await model.changeConnectors(.add(name: "newer", config: ["command": "x"], scope: .user), for: id) == nil)
        #expect(!runner.isProcessRunning && codex.sent(id, "config/mcpServer/reload").isEmpty)
    }
}
