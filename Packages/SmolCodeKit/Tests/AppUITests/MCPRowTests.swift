import Foundation
import Runners
import Testing
@testable import AppUI

/// The popover and the MCP Servers sheet (ADR 0135).
struct MCPRowTests {
    @Test func configFirstThenByNameAndUnavailableMarked() {
        let config = [MCPServer(name: "zeta", scope: .local, config: ["command": "z"])]
        let snapshot = MCPStatusSnapshot(at: Date(), servers: [
            MCPServerStatus(name: "claude.ai Slack", state: .needsAuth, origin: .claudeAI),
            MCPServerStatus(name: "plugin:design:asana", state: .connected, origin: .plugin, tools: [MCPTool(name: "a")], address: "https://mcp.asana.com/sse"),
            MCPServerStatus(name: "zeta", state: .failed, origin: .config, error: "Connection closed"),
        ])
        let rows = MCPRow.rows(config: config, status: snapshot)
        #expect(rows.map(\.title) == ["zeta", "Asana", "Slack"])
        #expect(rows.map(\.isUnavailable) == [true, false, true])
        #expect(rows[0].kind == "Local server" && rows[0].place == "z")
        #expect(rows[1].kind == "Design plugin" && rows[1].place == "mcp.asana.com")
        #expect(rows[2].kind == "claude.ai connector" && rows[2].place == nil)
    }

    @Test func aConfigServerMissingFromACheckedStatusIsNotLoaded() {
        let config = [MCPServer(name: "esp-evals", scope: .project, config: ["command": "node"])]
        let rows = MCPRow.rows(config: config, status: MCPStatusSnapshot(at: Date(), servers: []))
        #expect(rows[0].notLoaded && rows[0].isUnavailable)
    }

    @Test func withoutStatusOnlyConfigServersShowAndNoneIsUnavailable() {
        let rows = MCPRow.rows(config: [MCPServer(name: "db", scope: .project, config: ["url": "https://h.example/mcp"])], status: nil)
        #expect(rows.count == 1 && !rows[0].isUnavailable && rows[0].place == "https://h.example/mcp")
    }

    /// Codex's servers after a restart: the last status is kept, its config isn't read until Refresh. Remove… needs the scope.
    @Test func theLastStatusSaysWhichConfigAServerIsIn() {
        let snapshot = MCPStatusSnapshot(at: Date(), servers: [
            MCPServerStatus(name: "db", state: .connected, origin: .config, scope: "user"),
            MCPServerStatus(name: "plugin:a:b", state: .connected, origin: .plugin, scope: "user"),
        ])
        let rows = MCPRow.rows(config: [], status: snapshot)
        #expect(rows.first { $0.name == "db" }?.scope == .user && rows.first { $0.name == "plugin:a:b" }?.scope == nil)
    }
}
