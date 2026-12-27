import AppCore
import Foundation
import Processes
import Testing
@testable import Runners

/// The Connectors' requests against a real Codex (ADR 0229), only on request: `SMOLCODE_REAL_CODEX=<codex>`. A `CODEX_HOME` and servers of
/// its own in a temporary folder, no login and no turn, so no model is called and nothing of the user's is read or written.
@MainActor
struct CodexConnectorsProbe {
    private nonisolated static let codex = ProcessInfo.processInfo.environment["SMOLCODE_REAL_CODEX"]
    private static let server = #"""
    import sys, json
    for line in sys.stdin:
        m = json.loads(line); i = m.get("id"); k = m.get("method")
        if i is None: continue
        r = {}
        if k == "initialize": r = {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "p", "version": "1"}}
        if k == "tools/list": r = {"tools": [{"name": n, "description": n, "inputSchema": {"type": "object", "properties": {}}, "annotations": {"readOnlyHint": n == "read"}} for n in ("read", "write", "own")]}
        print(json.dumps({"jsonrpc": "2.0", "id": i, "result": r}), flush=True)
    """#

    @MainActor private struct Place {
        var root: URL, home: URL, repo: URL
        /// Its own: a stop ends every process marked with the Session's ID.
        let session = SessionID(UUID().uuidString)
        var launcher: SupervisedCodexLauncher
        var config: String { (try? String(contentsOf: home.appending(path: "config.toml"), encoding: .utf8)) ?? "" }
        func runner(_ rules: CodexConnectorRules, thread: String? = nil) -> CodexRunner {
            let lock = FileSessionLock(locksDirectory: root.appending(path: "locks-\(UUID().uuidString)"),
                                       registry: LiveSessionRegistry(directory: root.appending(path: "none")))
            let runner = CodexRunner(launcher: launcher, lock: lock, threadID: thread)
            runner.connectorRules = { rules }
            return runner
        }
    }

    private func place(_ codex: String) throws -> Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-probe-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = root.appending(path: "home"), repo = root.appending(path: "repo")
        for folder in [home, repo.appending(path: ".codex"), repo.appending(path: ".git")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try "ref: refs/heads/main\n".write(to: repo.appending(path: ".git/HEAD"), atomically: true, encoding: .utf8)
        let script = root.appending(path: "server.py")
        try Self.server.write(to: script, atomically: true, encoding: .utf8)
        func entry(_ name: String) -> String { "[mcp_servers.\(name)]\ncommand = \"python3\"\nargs = [\"\(script.path)\"]\n" }
        try """
        mcp_oauth_credentials_store = "file"
        cli_auth_credentials_store = "file"
        model = "none"
        model_provider = "mock"
        [model_providers.mock]
        name = "mock"
        base_url = "http://127.0.0.1:9/v1"
        wire_api = "responses"
        # about mine
        \(entry("mine"))disabled_tools = ["own"]
        \(entry("other"))
        """.write(to: home.appending(path: "config.toml"), atomically: true, encoding: .utf8)
        try entry("repo").write(to: repo.appending(path: ".codex/config.toml"), atomically: true, encoding: .utf8)
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: root.appending(path: "ledger")))
        return Place(root: root, home: home, repo: repo,
                     launcher: SupervisedCodexLauncher(supervisor: supervisor, executable: URL(fileURLWithPath: codex),
                                                       environment: ProcessInfo.processInfo.environment, home: home))
    }

    private func summary(_ report: CodexConnectorReport?) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: (report?.status ?? []).map { ($0.name, [$0.state.raw, $0.scope ?? ""] + $0.tools.map(\.name)) })
    }

    @Test(.enabled(if: codex != nil), .timeLimit(.minutes(2))) func rulesHoldAlsoWhenTheStartTrustsTheFolder() async throws {
        let place = try place(try #require(Self.codex))
        defer { try? FileManager.default.removeItem(at: place.root) }
        // The helper trusts nothing, so the repo's server is only known.
        let helper = try await CodexConnectorHelper.start(place.launcher, in: place.repo)
        let report = try await helper.report()
        await helper.stop()
        #expect(summary(report) == ["mine": ["connected", "user", "read", "write"], "other": ["connected", "user", "own", "read", "write"]])
        #expect(report.servers.map(\.name) == ["repo", "mine", "other"] && !place.config.contains("trust_level"))

        // A server that doesn't exist, one switched off, the user's own disabled tool, and tools blocked in the repo's server.
        let rules = CodexConnectorRules(selection: .excluding(["gone", "other"]), tools: ["mine": ["write": .block], "repo": ["write": .block], "nor": ["x": .allow]])
        let runner = place.runner(rules)
        try await runner.start(.new(place.session), cwd: place.repo)
        #expect(place.config.contains("trust_level = \"trusted\""))
        #expect(summary(try await runner.connectorReport(in: place.repo))
            == ["mine": ["connected", "user", "read"], "other": ["disabled", "user"], "repo": ["connected", "project", "own", "read"]])
        try await runner.reloadConnectors()
        #expect(summary(try await runner.connectorReport(in: place.repo))["repo"] == ["connected", "project", "own", "read"])
        await runner.shutdown()
    }

    @Test(.enabled(if: codex != nil), .timeLimit(.minutes(2))) func allOffHoldsInAFolderNotYetTrusted() async throws {
        let place = try place(try #require(Self.codex))
        defer { try? FileManager.default.removeItem(at: place.root) }
        let runner = place.runner(CodexConnectorRules(selection: .none))
        try await runner.start(.new(place.session), cwd: place.repo)
        #expect(summary(try await runner.connectorReport(in: place.repo)) == ["mine": ["disabled", "user"], "other": ["disabled", "user"], "repo": ["disabled", "project"]])
        await runner.shutdown()
    }

    @Test(.enabled(if: codex != nil), .timeLimit(.minutes(2))) func addAndRemoveChangeOnlyTheirOwnEntry() async throws {
        let place = try place(try #require(Self.codex))
        defer { try? FileManager.default.removeItem(at: place.root) }
        let before = place.config
        let runner = place.runner(CodexConnectorRules(selection: .excluding(["other"])))
        try await runner.start(.new(place.session), cwd: place.repo)
        let script = JSONValue.string(place.root.appending(path: "server.py").path)
        let after = try await CodexConnectorEditor.add("new.one", ["type": "stdio", "command": "python3", "args": [script], "env": ["K": "v"]],
                                                       taken: [], in: place.repo, launcher: place.launcher)
        #expect(after.map(\.name).contains("new.one") && place.config.contains(#"[mcp_servers."new.one"]"#))
        for (name, taken) in [("mine", [String]()), ("repo", []), ("plug", ["plug"])] {
            await #expect(throws: MCPConfigCommand.Failure.self) {
                _ = try await CodexConnectorEditor.add(name, ["command": "x"], taken: taken, in: place.repo, launcher: place.launcher)
            }
        }
        try await runner.reloadConnectors()
        #expect(summary(try await runner.connectorReport(in: place.repo))["new.one"] == ["connected", "user", "own", "read", "write"])
        _ = try await CodexConnectorEditor.remove("new.one", in: place.repo, launcher: place.launcher)
        try await runner.reloadConnectors()
        #expect(summary(try await runner.connectorReport(in: place.repo))["new.one"] == nil)
        await #expect(throws: MCPConfigCommand.Failure.self) { _ = try await CodexConnectorEditor.remove("repo", in: place.repo, launcher: place.launcher) }
        #expect(place.config.contains("# about mine") && before.split(separator: "\n").allSatisfy { place.config.contains($0) })
        // The thread has a rule for this one, so it can't take its removal and is restarted by the app.
        _ = try await CodexConnectorEditor.remove("other", in: place.repo, launcher: place.launcher)
        await #expect(throws: CodexError.self) { try await runner.reloadConnectors() }
        await runner.shutdown()
        let next = place.runner(CodexConnectorRules(selection: .excluding(["other"])))  // no turn was made, so there's nothing to resume
        try await next.start(.new(place.session), cwd: place.repo)
        #expect(summary(try await next.connectorReport(in: place.repo)).keys.sorted() == ["mine", "repo"])
        await next.shutdown()
        await #expect(throws: MCPConfigCommand.Failure.self) { try await place.launcher.signOut(of: "mine", in: place.repo) }
    }
}
