import AppCore
import Foundation
import Testing
@testable import Runners

/// Codex's MCP servers (ADR 0229; shapes: codex-facts, "MCP servers").
@MainActor
struct CodexConnectorsTests {
    private func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    /// `mine` and `both` are the user's, `repo` the project's, `demo@market` a plugin with a server of its own.
    private func read(trusted: Bool = true) -> JSONValue {
        let user = #"{"mine":{"command":"npx","args":["-y","x"],"env":{"TOKEN":"s3cret"},"disabled_tools":["own"]},"both":{"url":"https://h.example/mcp?key=s3cret","http_headers":{"X-Key":"s3cret"},"bearer_token_env_var":"T"}}"#
        let repo = #"{"repo":{"command":"node","args":["s.js"],"env":{"A":"s3cret"}},"both":{"enabled":false}}"#
        let effective = trusted ? String(user.dropLast()) + "," + #""repo":{"command":"node","args":["s.js"]}}"# : user
        return json(#"""
        {"config":{"mcp_servers":\#(effective),"plugins":{"demo@market":{"enabled":true,"mcp_servers":{"plug":{"disabled_tools":["p"]}}}}},
         "layers":[{"name":{"type":"project","dotCodexFolder":"/r/.codex"},"version":"v0","config":{"mcp_servers":\#(repo)}\#(trusted ? "" : #","disabledReason":"not trusted""#)},
                   {"name":{"type":"user","file":"/h/config.toml","profile":null},"version":"v1","config":{"mcp_servers":\#(user)}},
                   {"name":{"type":"system","file":"/etc/codex/config.toml"},"version":"v2","config":{}}]}
        """#)
    }

    // MARK: Rules

    @Test func aServerCodexDoesntKnowIsLeftOut() {
        let rules = CodexConnectorRules(selection: .excluding(["gone", "mine"]), tools: ["alsoGone": ["t": .block]])
        #expect(rules.overrides(for: CodexConnectorConfig(read())) == ["mcp_servers": ["mine": ["enabled": false]]])
        #expect(CodexConnectorRules(selection: .excluding(["gone"])).overrides(for: CodexConnectorConfig(read())) == nil)
    }

    @Test func blockedToolsJoinTheUsersOwn() {
        let rules = CodexConnectorRules(tools: ["mine": ["b": .block, "a": .block, "own": .block, "ok": .allow]])
        #expect(rules.overrides(for: CodexConnectorConfig(read())) == ["mcp_servers": ["mine": [
            "disabled_tools": ["own", "a", "b"], "tools": ["ok": ["approval_mode": "approve"]]]]])
    }

    @Test func aPluginsServerIsSetUnderItsPlugin() {
        let off = CodexConnectorRules(selection: .excluding(["plug"]), plugins: ["plug": "demo@market"])
        #expect(off.overrides(for: CodexConnectorConfig(read())) == ["plugins": ["demo@market": ["mcp_servers": ["plug": ["enabled": false]]]]])
        let blocked = CodexConnectorRules(tools: ["plug": ["t": .block]], plugins: ["plug": "demo@market"])
        #expect(blocked.overrides(for: CodexConnectorConfig(read()))?["plugins"]?["demo@market"]?["mcp_servers"]?["plug"] == ["disabled_tools": ["p", "t"]])
    }

    /// The start trusts the folder, and an entry without its command would break it: the whole one goes along, switched off.
    @Test func aRepoServerIsOffFromTheStartThatTrustsItsFolder() {
        for selection in [MCPSelection.excluding(["repo"]), .none] {
            let repo = CodexConnectorRules(selection: selection).overrides(for: CodexConnectorConfig(read(trusted: false)))?["mcp_servers"]?["repo"]
            #expect(repo == ["command": "node", "args": ["s.js"], "env": ["A": "s3cret"], "enabled": false])
        }
        // One that isn't switched off is never named: that would start it in a folder that stays untrusted.
        #expect(CodexConnectorRules(tools: ["repo": ["t": .block]]).overrides(for: CodexConnectorConfig(read(trusted: false))) == nil)
        #expect(CodexConnectorRules(selection: .none).overrides(for: CodexConnectorConfig(read()))
            == ["mcp_servers": ["mine": ["enabled": false], "both": ["enabled": false], "repo": ["enabled": false]]])
    }

    // MARK: The config

    @Test func theUISeesNoSecrets() throws {
        for trusted in [true, false] {
            let config = CodexConnectorConfig(read(trusted: trusted))
            #expect(config.servers.map(\.name) == ["repo", "both", "mine"] && config.servers.map(\.scope) == [.project, .user, .user])
            #expect(config.servers.map(\.summary.keys) == [trusted ? [] : ["A"], ["Authorization", "X-Key"], ["TOKEN"]])
            #expect(config.servers.map(\.summary.target) == ["node s.js", "https://h.example/mcp", "npx -y x"])
            #expect(config.servers.allSatisfy { !"\($0.config["env"] ?? "")\($0.config["headers"] ?? "")".contains("s3cret") })
        }
        #expect(CodexConnectorConfig(read()).onlyChangedByProject("both") && !CodexConnectorConfig(read()).onlyChangedByProject("repo"))
    }

    // MARK: The status

    private func status(_ fields: String) -> MCPServerStatus? { MCPServerStatus(codex: json("{\"name\":\"s\",\(fields)}")) { _ in .project } }

    @Test func statesComeFromTheThreadAndOnlyThenFromTheSignIn() {
        #expect(status(#""runtimeStatus":"connected","authStatus":"notLoggedIn","tools":{}"#)?.state == .connected)
        #expect(status(#""runtimeStatus":"notStarted","authStatus":"unsupported","tools":{}"#)?.state == .connected)
        #expect(status(#""runtimeStatus":"starting","tools":{}"#)?.state == .pending)
        #expect(status(#""runtimeStatus":"disabled","tools":{}"#)?.state == .disabled)
        #expect(status(#""runtimeStatus":"authenticationRequired","authStatus":"notLoggedIn","toolsError":"x","tools":{}"#)?.state == .needsAuth)
        #expect(status(#""runtimeStatus":"failed","authStatus":"notLoggedIn","toolsError":"x","tools":{}"#)?.state == .needsAuth)
        let failed = status(#""runtimeStatus":"failed","authStatus":"unknown","toolsError":"MCP startup failed: no","tools":{}"#)
        #expect(failed?.state == .failed && failed?.error == "no" && failed?.scope == "project" && failed?.signedIn == false)
    }

    @Test func aRowKeepsItsToolsPluginAndAddress() {
        let row = status(#""runtimeStatus":"connected","authStatus":"oAuth","pluginId":"demo@market","httpUrl":"https://u:p@h.example/mcp?key=1","tools":{"w":{"description":"W"},"r":{"annotations":{"readOnlyHint":true}}}"#)
        #expect(row?.tools == [MCPTool(name: "r", readOnly: true), MCPTool(name: "w", description: "W")])
        #expect(row?.origin == .plugin && row?.pluginID == "demo@market" && row?.pluginName == "Demo" && row?.scope == nil)
        #expect(row?.address == "https://h.example/mcp" && row?.signedIn == true)
        #expect(MCPServerStatus(codex: ["name": "codex_apps", "tools": [:]]) { _ in .user } == nil)
    }

    @Test func errorsSayWhatWentWrong() {
        let long = "MCP startup failed: handshaking with MCP server failed: Send message error Transport [a::B<c::D<e>>>] error: Client error: HTTP request failed: http/request failed: error sending request for url (http://127.0.0.1:9/mcp?key=1), when send initialize request: Send message error"
        #expect(MCPServerStatus.short(long) == "error sending request")
        #expect(MCPServerStatus.short("MCP startup failed: handshaking with MCP server failed: connection closed: initialize response: connection closed: initialize response")
            == "connection closed: initialize response")
        #expect(MCPServerStatus.short("MCP startup failed: Environment variable T for MCP server 's' is not set") == "Environment variable T for MCP server 's' is not set")
        #expect(MCPServerStatus.short("").isEmpty)
    }

    // MARK: Over the wire

    /// Answers with what `answer` has for the `n`th request of a method; nil: an error.
    @MainActor private final class Server {
        let connection = InMemoryConnection()
        var launcher: CodexRunnerTests.Launcher { CodexRunnerTests.Launcher(connection) }
        private(set) var asked: [(method: String, params: JSONValue)] = []

        init(_ answer: @escaping @MainActor (String, Int) -> String?) {
            Task { [self] in
                var seen = 0
                while !connection.terminated {
                    let lines = connection.written
                    for line in lines.dropFirst(seen) {
                        guard let j = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), let id = j["id"]?.doubleValue,
                              let method = j["method"]?.stringValue else { continue }
                        let n = params(method).count
                        asked.append((method, j["params"] ?? .null))
                        connection.emit((method == "initialize" ? "{}" : answer(method, n)).map { #"{"id":\#(Int(id)),"result":\#($0)}"# }
                            ?? #"{"id":\#(Int(id)),"error":{"message":"no \#(method)"}}"#)
                    }
                    seen = lines.count
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
        func params(_ method: String) -> [JSONValue] { asked.filter { $0.method == method }.map(\.params) }
    }
    private func text(_ value: JSONValue) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
    private let cwd = FileManager.default.temporaryDirectory

    private func run(_ server: Server, _ rules: CodexConnectorRules, thread: String? = nil) async throws -> CodexRunner {
        let dir = cwd.appending(path: "codex-\(UUID().uuidString)")
        let lock = FileSessionLock(locksDirectory: dir, registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
        let runner = CodexRunner(launcher: server.launcher, lock: lock, threadID: thread, closeGrace: .milliseconds(50))
        runner.connectorRules = { rules }
        try await runner.start(thread == nil ? .new(SessionID("s")) : .resume(SessionID("s")), cwd: cwd)
        return runner
    }

    @Test func rulesGoAlongWithEveryStart() async throws {
        let config = text(read())
        for thread in [nil, "T"] {
            let server = Server { method, _ in method == "config/read" ? config : #"{"thread":{"id":"T"}}"# }
            let runner = try await run(server, CodexConnectorRules(selection: .excluding(["mine", "gone"])), thread: thread)
            #expect(server.params(thread == nil ? "thread/start" : "thread/resume").map { $0["config"] } == [["mcp_servers": ["mine": ["enabled": false]]]])
            #expect(server.params("config/read") == [["cwd": .string(cwd.path), "includeLayers": true]])
            await runner.shutdown()
        }
    }

    @Test func withoutRulesNothingIsReadOrSent() async throws {
        let server = Server { _, _ in #"{"thread":{"id":"T"}}"# }
        let runner = try await run(server, CodexConnectorRules())
        #expect(server.params("config/read").isEmpty && server.params("thread/start").map { $0["config"] } == [nil])
        await runner.shutdown()
    }

    /// The first thread loaded the repo's server without its tools' rules.
    @Test func aThreadThatTrustedItsFolderIsReplacedWhenARepoServerHasBlockedTools() async throws {
        let before = text(read(trusted: false)), after = text(read())
        let server = Server { method, n in
            switch method {
            case "config/read": n == 0 ? before : after
            case "thread/start": #"{"thread":{"id":"T\#(n)","path":"/x/rollout-1-T\#(n).jsonl"}}"#
            default: "{}"
            }
        }
        let runner = try await run(server, CodexConnectorRules(tools: ["repo": ["t": .block]]))
        #expect(server.params("thread/start").map { $0["config"] } == [nil, ["mcp_servers": ["repo": ["disabled_tools": ["t"]]]]])
        #expect(server.params("thread/unsubscribe") == [["threadId": "T0"]] && runner.threadID == "T1")
        // The one that was given up may never say that its servers started.
        var startup = CodexConnectorStartup()
        startup.note(["threadId": "T0", "name": "repo", "status": "starting"])
        startup.note(["threadId": "T1", "name": "repo", "status": "starting"])
        #expect(!startup.isOver(in: "T1"))
        startup.note(["threadId": "T1", "name": "repo", "status": "ready"])
        #expect(startup.isOver(in: "T1") && !startup.isOver(in: "T0"))
        await runner.shutdown()
        // Still not trusted: the server wasn't loaded, and the thread is fine.
        let untrusted = Server { method, n in method == "config/read" ? before : #"{"thread":{"id":"T\#(n)"}}"# }
        let other = try await run(untrusted, CodexConnectorRules(tools: ["repo": ["t": .block]]))
        #expect(untrusted.params("thread/start").count == 1 && other.threadID == "T0")
        await other.shutdown()
    }

    // MARK: Changes

    @Test func anAddedServerIsWrittenAgainstTheVersionThatWasRead() async throws {
        let config = text(read())
        let server = Server { method, _ in method == "config/read" ? config : #"{"status":"ok"}"# }
        _ = try await CodexConnectorEditor.add("a.b", ["type": "http", "url": "https://n.example/mcp", "headers": ["K": "v"]], taken: [], in: cwd, launcher: server.launcher)
        #expect(server.params("config/value/write") == [["keyPath": #"mcp_servers."a.b""#, "mergeStrategy": "replace", "expectedVersion": "v1",
                                                         "value": ["url": "https://n.example/mcp", "http_headers": ["K": "v"]]]])
        #expect(server.connection.terminated && server.params("thread/start").isEmpty)
    }

    @Test func aTakenNameIsRefusedWhoeverHasIt() async throws {
        for (name, trusted) in [("mine", true), ("repo", true), ("repo", false), ("plug", true)] {
            let config = text(read(trusted: trusted))
            let server = Server { method, _ in method == "config/read" ? config : "{}" }
            await #expect(throws: MCPConfigCommand.Failure(message: "There's already a server named \(name).")) {
                _ = try await CodexConnectorEditor.add(name, ["command": "x"], taken: ["plug"], in: cwd, launcher: server.launcher)
            }
            #expect(server.params("config/value/write").isEmpty && server.connection.terminated)
        }
    }

    @Test func onlyAServerOfTheUsersOwnIsRemoved() async throws {
        let config = text(read())
        let server = Server { method, _ in method == "config/read" ? config : #"{"status":"ok"}"# }
        _ = try await CodexConnectorEditor.remove("mine", in: cwd, launcher: server.launcher)
        #expect(server.params("config/value/write").map { $0["value"] } == [.null] && server.params("config/value/write")[0]["expectedVersion"] == "v1")
        // `both` is changed by the repo, and what's left of it would break every start there.
        for name in ["repo", "gone", "both"] {
            let server = Server { method, _ in method == "config/read" ? config : #"{"status":"ok"}"# }
            await #expect(throws: MCPConfigCommand.Failure.self) { _ = try await CodexConnectorEditor.remove(name, in: cwd, launcher: server.launcher) }
            #expect(server.params("config/value/write").isEmpty)
        }
    }

    /// Something else wrote the config after it was read: nothing is overwritten, and the user reads Codex's own words.
    @Test func aVersionConflictIsShownAndNotTriedAgain() async throws {
        let config = text(read())
        let server = Server { method, _ in method == "config/read" ? config : nil }
        await #expect(throws: MCPConfigCommand.Failure(message: "no config/value/write")) {
            _ = try await CodexConnectorEditor.remove("mine", in: cwd, launcher: server.launcher)
        }
        #expect(server.params("config/value/write").count == 1 && server.connection.terminated)
    }

    @Test func aHelperAsksAThreadThatTrustsNothing() async throws {
        let config = text(read())
        let server = Server { method, _ in
            switch method {
            case "config/read": config
            case "thread/start": #"{"thread":{"id":"H"}}"#
            case "mcpServerStatus/list": #"{"data":[{"name":"repo","runtimeStatus":"connected","authStatus":"unsupported","tools":{}}],"nextCursor":null}"#
            default: nil
            }
        }
        let helper = try await CodexConnectorHelper.start(server.launcher, in: cwd)
        let report = try await helper.report()
        #expect(report.status.map(\.name) == ["repo"] && report.status[0].scope == "project" && report.servers.count == 3)
        _ = try await helper.report()
        await helper.stop()
        let start = server.params("thread/start")
        #expect(start.count == 1 && start[0]["ephemeral"] == true && start[0]["sandbox"] == "read-only")
        #expect(server.params("mcpServerStatus/list").allSatisfy { $0["detail"] == "toolsAndAuthOnly" && $0["threadId"] == "H" })
    }

    @Test func aSignInEndsWithItsOwnNotification() async throws {
        let server = Server { method, n in
            switch method {
            case "thread/start": #"{"thread":{"id":"H"}}"#
            case "mcpServer/oauth/login": #"{"authorizationUrl":"https://a.example/authorize","loginId":"L\#(n)"}"#
            default: nil
            }
        }
        let helper = try await CodexConnectorHelper.start(server.launcher, in: cwd)
        func ends(_ login: String, _ rest: String) async throws {
            server.connection.emit(#"{"method":"mcpServer/oauthLogin/completed","params":{"name":"s","loginId":"\#(login)",\#(rest)}}"#)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await helper.signIn("s").url.absoluteString == "https://a.example/authorize")
        #expect(helper.signInEnd("s") == nil)
        try await ends("L0", #""success":false,"error":"timed out""#)
        #expect(helper.signInEnd("s") == .failed("timed out"))
        _ = try await helper.signIn("s")
        #expect(helper.signInEnd("s") == nil)
        try await ends("L1", #""success":true"#)
        #expect(helper.signInEnd("s") == .signedIn)
        await helper.stop()
    }
}
