import AppCore
import Foundation
import Testing
@testable import Runners

struct MCPServersTests {
    /// A fake home with `.claude.json` and a repo with `.mcp.json`.
    private func setUp() throws -> (claudeJSON: URL, repo: URL, cleanup: () -> Void) {
        let root = FileManager.default.temporaryDirectory.appending(path: "mcp-\(UUID().uuidString)")
        let repo = root.appending(path: "code/app")
        try FileManager.default.createDirectory(at: repo.appending(path: "sub"), withIntermediateDirectories: true)
        let claudeJSON = root.appending(path: ".claude.json")
        let home: JSONValue = .object([
            "mcpServers": .object(["shared": .object(["command": .string("user-shared")]),
                                   "userOnly": .object(["command": .string("u")])]),
            "projects": .object([repo.appending(path: "sub").standardizedFileURL.path: .object([
                "mcpServers": .object(["shared": .object(["command": .string("local-shared")])]),
                "disabledMcpjsonServers": .array([.string("off")]),
            ])]),
        ])
        try JSONEncoder().encode(home).write(to: claudeJSON)
        let mcp: JSONValue = .object(["mcpServers": .object([
            "db": .object(["command": .string("db-server")]), "off": .object(["command": .string("x")]),
        ])])
        try JSONEncoder().encode(mcp).write(to: repo.appending(path: ".mcp.json"))
        return (claudeJSON, repo, { try? FileManager.default.removeItem(at: root) })
    }

    @Test func settingsFilesRejectProjectServers() throws {
        let (claudeJSON, repo, cleanup) = try setUp()
        defer { cleanup() }
        let folder = repo.appending(path: "sub")
        try FileManager.default.createDirectory(at: folder.appending(path: ".claude"), withIntermediateDirectories: true)
        try Data(#"{"enabledMcpjsonServers":["x"],"disabledMcpjsonServers":["db"]}"#.utf8)
            .write(to: folder.appending(path: ".claude/settings.local.json"))
        let settings = MCPDiscovery.settingsFiles(configFolder: repo.appending(path: "nowhere"), folder: folder)
        let names = MCPDiscovery.servers(claudeJSON: claudeJSON, folder: folder, settings: settings).map(\.name)
        #expect(!names.contains("db") && !names.contains("off"))
        #expect(MCPDiscovery.servers(claudeJSON: claudeJSON, folder: folder).map(\.name).contains("db"))
    }

    @Test func discoveryFollowsCLIPrecedenceAndSkipsDisabled() throws {
        let (claudeJSON, repo, cleanup) = try setUp()
        defer { cleanup() }
        let servers = MCPDiscovery.servers(claudeJSON: claudeJSON, folder: repo.appending(path: "sub"))
        #expect(servers.map(\.name) == ["shared", "db", "userOnly"])
        #expect(servers.map(\.scope) == [.local, .project, .user])
        // Local wins over user for the same name; the project file is found in an ancestor folder.
        #expect(servers[0].config["command"]?.stringValue == "local-shared")
        #expect(!servers.contains { $0.name == "off" })
    }

    @Test func missingFilesMeanNoServers() {
        let nowhere = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        #expect(MCPDiscovery.servers(claudeJSON: nowhere.appending(path: ".claude.json"), folder: nowhere).isEmpty)
    }

    @Test func selectionFlags() throws {
        let servers = [MCPServer(name: "db", scope: .project, config: .object(["command": .string("db")])),
                       MCPServer(name: "web", scope: .user, config: .object(["url": .string("https://x/y")]))]
        #expect(MCPSelection.all.arguments(servers: servers).isEmpty)
        #expect(MCPSelection.none.arguments(servers: servers) == ["--mcp-config", #"{"mcpServers":{}}"#, "--strict-mcp-config"])
        let only = MCPSelection.only(["web", "gone"]).arguments(servers: servers)
        #expect(only.first == "--mcp-config" && only.last == "--strict-mcp-config")
        let config = try JSONDecoder().decode(JSONValue.self, from: Data(only[1].utf8))
        #expect(config["mcpServers"]?.objectValue?.keys.sorted() == ["web"])
        #expect(config["mcpServers"]?["web"]?["url"]?.stringValue == "https://x/y")
        // Round trip, as stored per Session.
        let stored = try JSONEncoder().encode(MCPSelection.only(["a"]))
        #expect(try JSONDecoder().decode(MCPSelection.self, from: stored) == .only(["a"]))
    }

    @Test func ancestorWalkAlwaysEndsAtTheRoot() {
        #expect(MCPDiscovery.ancestors(of: "/Users/x/proj") == ["/Users/x/proj", "/Users/x", "/Users", "/"])
        #expect(MCPDiscovery.ancestors(of: "/") == ["/"])
        #expect(MCPDiscovery.ancestors(of: "/a/b/../c/") == ["/a/c", "/a", "/"])
        #expect(MCPDiscovery.ancestors(of: "relative/path").isEmpty)
        // Whatever URL form the open panel hands over, discovery returns.
        let folders = [URL(fileURLWithPath: "/"), URL(fileURLWithPath: "projects", relativeTo: URL(fileURLWithPath: "/Users/x/")),
                       URL(string: "file:///Users/x/projects/")!, URL(fileURLWithPath: "")]
        for folder in folders {
            _ = MCPDiscovery.servers(claudeJSON: URL(fileURLWithPath: "/nonexistent/.claude.json"), folder: folder)
        }
    }
}

/// `claude auth status --json` (cli-facts, "Config folders and accounts"; ADR 0109).
struct AccountAuthTests {
    @Test func parsesLoggedOut() throws {
        let json = #"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty", "configDirectory": "/tmp/a", "projectsDirectory": "/tmp/a/projects", "loginExpiresAt": null}"#
        let s = try #require(AccountAuthStatus.parse(Data(json.utf8)))
        #expect(!s.loggedIn && s.method == "none" && s.configDirectory == "/tmp/a" && !s.isFromEnvironment)
    }

    @Test func parsesLoggedInAndEnvironmentOverrides() throws {
        let json = #"{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "email": "me@example.com", "orgName": "Example", "subscriptionType": "team"}"#
        let s = try #require(AccountAuthStatus.parse(Data(json.utf8)))
        #expect(s.loggedIn && s.email == "me@example.com" && s.organization == "Example" && !s.isFromEnvironment)
        let key = try #require(AccountAuthStatus.parse(Data(#"{"loggedIn": true, "authMethod": "api_key", "apiKeySource": "ANTHROPIC_API_KEY"}"#.utf8)))
        #expect(key.isFromEnvironment)
        #expect(AccountAuthStatus.parse(Data("not json".utf8)) == nil)
    }

    @Test func loginScriptSetsOrUnsetsTheFolderQuoted() {
        let exe = URL(fileURLWithPath: "/opt/claude")
        let work = AccountAuth.loginScript(executable: exe, config: ClaudeConfigFolder(path: "/Users/me/it's work"))
        #expect(work.contains(#"export CLAUDE_CONFIG_DIR='/Users/me/it'\''s work'"#))
        #expect(work.contains("'/opt/claude' auth login"))
        let def = AccountAuth.loginScript(executable: exe, config: .default)
        #expect(def.contains("unset CLAUDE_CONFIG_DIR"))
    }

    @Test func notLoggedInReplyCarriesTheError() throws {
        let line = #"{"type":"assistant","message":{"id":"x","model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"Not logged in · Please run /login"}]},"error":"authentication_failed","session_id":"s"}"#
        guard case .assistant(let m) = HeadlessEvent(line: line) else { Issue.record("not an assistant event"); return }
        #expect(m.error == "authentication_failed")
    }
}
