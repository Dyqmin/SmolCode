import AppCore
import Foundation
import Testing
@testable import Runners

/// ADRs 0129 (status, sign-in, every server switchable) and 0130 (the editor through `claude mcp`).
struct MCPStatusTests {
    @Test func toolPatternNormalizesLikeTheCLI() {
        #expect(MCPServer.toolPattern("claude.ai Atlassian") == "mcp__claude_ai_Atlassian")
        #expect(MCPServer.toolPattern("plugin:design:asana") == "mcp__plugin_design_asana")
        #expect(MCPServer.toolPattern("my-db_2") == "mcp__my-db_2")
        #expect(MCPServer.toolPattern("café") == "mcp__caf_")
    }

    @Test func excludingDeniesToolsInOneArgument() {
        #expect(MCPSelection.excluding([]).arguments(servers: []).isEmpty)
        #expect(MCPSelection.excluding(["claude.ai Slack", "db"]).arguments(servers: [])
                == ["--disallowedTools=mcp__claude_ai_Slack,mcp__db"])
    }

    @Test func togglingCollapsesToAllAndNone() {
        let known = ["a", "b", "c"]
        #expect(MCPSelection.all.toggling("b", known: known) == .excluding(["b"]))
        #expect(MCPSelection.excluding(["b"]).toggling("b", known: known) == .all)
        #expect(MCPSelection.none.toggling("a", known: known) == .excluding(["b", "c"]))
        #expect(MCPSelection.excluding(["b", "c"]).toggling("a", known: known) == .none)
        // An older `.only` choice: plugin servers (not in it) stay off after the switch.
        #expect(MCPSelection.only(["a"]).toggling("b", known: known) == .excluding(["c"]))
    }

    @Test func excludingSurvivesStorage() throws {
        let stored = try JSONEncoder().encode(MCPSelection.excluding(["claude.ai Slack"]))
        #expect(try JSONDecoder().decode(MCPSelection.self, from: stored) == .excluding(["claude.ai Slack"]))
    }

    @Test func statusRowsKeepNoConfig() throws {
        // The shape of a 2.1.339 `mcp_status` reply (cli-facts), with made-up values.
        let reply = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"mcpServers":[
          {"name":"plugin:design:asana","status":"needs-auth","error_code":"CLIENT_REGISTRATION_UNAVAILABLE",
           "config":{"type":"http","url":"https://example.invalid/sse"},"transport":"http","scope":"dynamic","source":"plugin"},
          {"name":"claude.ai Docs","status":"connected","config":{"type":"claudeai-proxy","url":"https://x","id":"y"},
           "transport":"claudeai-proxy","scope":"claudeai","source":"claudeai","tools":[{"name":"a"},{"name":"b"}]},
          {"name":"db","status":"failed","error":"Connection closed","scope":"local","source":"local"},
          {"name":"new","status":"sleepy","scope":"user"},
          {"status":"connected"}
        ]}
        """#.utf8))
        let list = MCPServerStatus.list(reply)
        #expect(list.map(\.name) == ["plugin:design:asana", "claude.ai Docs", "db", "new"])
        #expect(list[0].origin == .plugin && list[0].state == .needsAuth && !list[0].canSignIn)
        #expect(list[1].origin == .claudeAI && list[1].toolCount == 2)
        #expect(list[2].origin == .config && list[2].error == "Connection closed")
        #expect(list[3].state == .other("sleepy"))
    }

    @Test func authStartReadsTheBrowserPage() throws {
        let oauth: JSONValue = ["authUrl": "https://auth.example/authorize?x=1", "requiresUserAction": .bool(true),
                                "callbackExpected": .bool(true), "callbackPort": .number(52249)]
        #expect(MCPAuthStart(oauth) == MCPAuthStart(url: URL(string: "https://auth.example/authorize?x=1")!, callbackExpected: true))
        let claudeAI: JSONValue = ["authUrl": "https://claude.ai/api/x/mcp/start-auth/y", "callbackExpected": .bool(false)]
        #expect(MCPAuthStart(claudeAI)?.callbackExpected == false)
        #expect(MCPAuthStart(["requiresUserAction": .bool(false)]) == nil)
    }

    @Test func draftBuildsStdioAndHTTPDefinitions() throws {
        var d = MCPServerDraft()
        d.name = "gh"
        d.commandLine = #"npx -y "@org/server name" --flag=a\ b"#
        d.pairs = "TOKEN = abc=def\n\nOTHER=1"
        #expect(try d.config() == ["type": "stdio", "command": "npx",
                                   "args": .array(["-y", "@org/server name", "--flag=a b"]),
                                   "env": ["TOKEN": "abc=def", "OTHER": "1"]])
        d.transport = .http
        d.url = " https://mcp.example.com/mcp "
        d.pairs = "Authorization: Bearer x:y"
        #expect(try d.config() == ["type": "http", "url": "https://mcp.example.com/mcp",
                                   "headers": ["Authorization": "Bearer x:y"]])
    }

    @Test func draftRejectsWhatTheCLIWouldNot() {
        var d = MCPServerDraft()
        #expect(throws: MCPServerDraft.Problem.name) { try d.config() }
        d.name = "bad name"
        #expect(throws: MCPServerDraft.Problem.name) { try d.config() }
        d.name = "ok"
        #expect(throws: MCPServerDraft.Problem.command) { try d.config() }
        d.transport = .sse
        d.url = "ftp://x"
        #expect(throws: MCPServerDraft.Problem.url) { try d.config() }
        d.url = "https://x"
        d.pairs = "no separator"
        #expect(throws: MCPServerDraft.Problem.pair("no separator")) { try d.config() }
    }

    @Test func summaryHidesSecrets() {
        let web = MCPServer(name: "w", scope: .user, config: ["type": "http", "url": "https://u:p@h.example/mcp?key=secret",
                                                               "headers": ["Authorization": "Bearer secret"]])
        #expect(web.summary.target == "https://h.example/mcp")
        #expect(web.summary.keys == ["Authorization"])
        let cmd = MCPServer(name: "c", scope: .local, config: ["command": "node", "args": .array(["s.js"]), "env": ["B": "2", "A": "1"]])
        #expect(cmd.transport == "stdio")
        #expect(cmd.summary.target == "node s.js" && cmd.summary.keys == ["A", "B"])
    }

    @Test func configCommandsEndOptionsBeforeTheName() {
        #expect(MCPConfigCommand.remove(name: "-x", scope: .project).arguments == ["mcp", "remove", "--scope", "project", "--", "-x"])
        #expect(MCPConfigCommand.logout(name: "w").arguments == ["mcp", "logout", "--", "w"])
        #expect(MCPConfigCommand.add(name: "w", config: ["type": "http", "url": "https://a/b"], scope: .user).arguments
                == ["mcp", "add-json", "--scope", "user", "--", "w", #"{"type":"http","url":"https://a/b"}"#])
    }

    @Test func statusNamesLikeTheDesktopApp() throws {
        let reply = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"mcpServers":[
          {"name":"plugin:design:google calendar","status":"failed","error":"No URL configured for this server",
           "config":{"type":"http","url":"https://gcal.example.com/mcp?k=1"},"scope":"dynamic","source":"plugin"},
          {"name":"claude.ai Claude Data","status":"connected","config":{"type":"claudeai-proxy","url":"https://proxy.example/x"},
           "scope":"claudeai","source":"claudeai"},
          {"name":"db","status":"needs-auth","scope":"local"}
        ]}
        """#.utf8))
        let list = MCPServerStatus.list(reply)
        #expect(list[0].displayName == "Google Calendar" && list[0].pluginName == "Design")
        #expect(list[0].host == "gcal.example.com" && list[0].isUnavailable)
        #expect(list[1].displayName == "Claude Data" && list[1].host == "proxy.example" && !list[1].isUnavailable)
        #expect(list[2].displayName == "db" && list[2].isUnavailable)
    }

    @Test func toolsAddressAndNeverConnected() throws {
        let reply = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"mcpServers":[
          {"name":"claude.ai Atlassian","status":"connected","source":"claudeai","scope":"claudeai",
           "config":{"type":"claudeai-proxy","url":"https://u:p@mcp.example.com/v1/mcp?token=secret#x","id":"i"},
           "tools":[{"name":"getJiraIssue","description":"Get issue","annotations":{"readOnly":true}},
                    {"name":"createJiraIssue","annotations":{"readOnly":false,"destructive":true}},{"description":"no name"}]},
          {"name":"claude.ai Atlassian MCP","status":"needs-auth","source":"claudeai","neverConnected":true,
           "config":{"type":"claudeai-proxy","url":"https://mcp.example.com/v2/mcp"}}
        ]}
        """#.utf8))
        let list = MCPServerStatus.list(reply)
        #expect(list[0].address == "https://mcp.example.com/v1/mcp" && list[0].host == "mcp.example.com")
        #expect(list[0].tools == [MCPTool(name: "getJiraIssue", description: "Get issue", readOnly: true),
                                  MCPTool(name: "createJiraIssue", readOnly: false)])
        #expect(!list[0].neverConnected && list[1].neverConnected)
        #expect(MCPTool.rule(server: "claude.ai Atlassian", tool: "getJiraIssue") == "mcp__claude_ai_Atlassian__getJiraIssue")
    }

    @Test func launchRulesAreTwoSingleArgumentsDenyWinning() {
        #expect(MCPLaunchRules.arguments(deny: [], allow: []).isEmpty)
        #expect(MCPLaunchRules.arguments(deny: ["mcp__a", "mcp__a", "mcp__b__x"], allow: ["mcp__b__x", "mcp__b__y"])
                == ["--disallowedTools=mcp__a,mcp__b__x", "--allowedTools=mcp__b__y"])
        #expect(MCPSelection.excluding(["s"]).excludedServers == ["s"] && MCPSelection.none.excludedServers.isEmpty)
    }

    @Test func toolNameShowsItsServer() {
        let a = MCPToolName("mcp__claude_ai_Atlassian__getAccessibleAtlassianResources")
        #expect(a?.serverLabel == "Atlassian (claude.ai)" && a?.tool == "getAccessibleAtlassianResources")
        #expect(MCPToolName("mcp__plugin_design_asana__search")?.serverLabel == "design asana")
        #expect(MCPToolName("mcp__db__query")?.serverLabel == "db")
        #expect(MCPToolName("Bash") == nil && MCPToolName("mcp__x") == nil)
    }

    @Test func helperStartsNoTurnAndSavesNothing() {
        #expect(MCPHelperProcess.arguments.contains("--no-session-persistence"))
        #expect(!MCPHelperProcess.arguments.contains("--include-partial-messages"))
    }
}
