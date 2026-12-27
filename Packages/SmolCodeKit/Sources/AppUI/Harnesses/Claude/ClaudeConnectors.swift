import AppCore
import Foundation
import Runners

/// Claude Code's MCP servers (ADRs 0129–0135): read from its config files, asked about over the control channel, switched by flags at each
/// spawn, changed through `claude mcp`.
@MainActor
final class ClaudeConnectors: HarnessConnectors {
    unowned var context: (any HarnessContext)!
    /// The config's servers, for a few seconds per folder: the card asks on every redraw, and `~/.claude.json` can be large.
    private var cache: [String: (at: Date, servers: [MCPServer])] = [:]

    let traits = ConnectorTraits(
        readingIsFree: true, signsInWithHelper: false, listsChangesAtOnce: false, addScopes: [.local, .project, .user], removeScopes: [.local, .project, .user],
        transports: [.stdio, .http, .sse], projectFile: ".mcp.json", defaultPolicy: ("Needs approval", "hand.raised"),
        policyNote: "Choose when Claude may use these tools in Sessions started from this app. Rules in Claude Code's own settings still apply, and Bypass mode asks for nothing.",
        beforeStatus: "Only connectors in this folder's config are known until Refresh or the first message.",
        notLoaded: "rejected or waiting for approval in its settings",
        intro: { "The MCP servers and claude.ai connectors Claude Code loads in \($0). Adding, removing and signing out are done by Claude Code (claude mcp) and apply to every Session that starts afterwards, here and in the terminal." })

    /// The Account's number, as it was stored before other harnesses had Connectors.
    func storageKey(of id: SessionID) -> String { String(context.account(of: id).id ?? 0) }

    private func cacheKey(_ id: SessionID, _ folder: URL) -> String { storageKey(of: id) + ":" + folder.standardizedFileURL.path }

    /// Servers the CLI would load for the folder from its config files (user, local and project scope).
    func servers(of id: SessionID, in folder: URL) -> [MCPServer] {
        let key = cacheKey(id, folder)
        if let hit = cache[key], Date().timeIntervalSince(hit.at) < 5 { return hit.servers }
        let settings = MCPDiscovery.settingsFiles(configFolder: context.account(of: id).config.folder, folder: folder)
        let servers = MCPDiscovery.servers(claudeJSON: context.claudeJSON(of: id), folder: folder, settings: settings)
        cache[key] = (Date(), servers)
        return servers
    }

    func running(_ id: SessionID) -> (any ConnectorControl)? {
        guard let claude = context.runtimes[id]?.claude, claude.isProcessRunning else { return nil }
        return ClaudeConnectorControl(claude)
    }

    func startHelper(for id: SessionID, in folder: URL, services: RunnerServices) async throws -> (any ConnectorControl)? {
        guard let executable = services.executable else { return nil }
        let helper = try await MCPHelperProcess.start(supervisor: services.supervisor, executable: executable, cwd: folder,
                                                      environment: services.environment.values,
                                                      accountEnvironment: context.account(of: id).config.environment)
        return ClaudeConnectorControl(helper) { await helper.stop() }
    }

    /// Its status has every server and tool, whatever the flags deny.
    func complete(_ status: [MCPServerStatus], from last: [MCPServerStatus], choice: ConnectorChoice) -> [MCPServerStatus] { status }

    func change(_ change: MCPConfigCommand, for id: SessionID, in folder: URL, services: RunnerServices) async throws {
        guard let executable = services.executable else { throw MCPConfigCommand.Failure(message: "Claude Code isn't available.") }
        _ = try await change.run(supervisor: services.supervisor, executable: executable, cwd: folder,
                                 environment: services.environment.values, accountEnvironment: context.account(of: id).config.environment)
        cache[cacheKey(id, folder)] = nil
    }

    /// A running process keeps what it loaded (ADR 0130).
    func serversChanged(for id: SessionID) async -> [SessionID] { [] }

    func signInFailure(_ error: any Error) -> String {
        let text = "\(error)"
        if text.contains("dynamic client registration") || text.contains("registration_unavailable") {
            return "This server's sign-in doesn't accept Claude Code as a client. It needs a client ID set in its config."
        }
        return "Couldn't start the sign-in: " + text
    }

    /// The flags for the next spawn: the folder's switches (ADR 0135), servers known to need a sign-in or to have failed (ADR 0131), and the
    /// per-tool permissions (ADR 0132).
    static func arguments(_ choice: ConnectorChoice, appTools: AppToolRegistry) -> [String] {
        let selection = choice.selection
        var strict = selection.strictArguments
        // App tools (ADR 0142) are declared inline; they survive `--strict-mcp-config`, so with every Connector
        // off they're the only server.
        if !appTools.isEmpty {
            strict = ["--mcp-config", appTools.mcpConfig] + (selection == .none ? ["--strict-mcp-config"] : [])
        }
        var deny = selection.excludedServers.map(MCPServer.toolPattern)
        if selection != .none { deny += choice.known.filter(\.isUnavailable).map { MCPServer.toolPattern($0.name) } }
        func rules(_ wanted: MCPToolPolicy) -> [String] {
            choice.tools.flatMap { server, tools in tools.filter { $0.value == wanted }.keys.map { MCPTool.rule(server: server, tool: $0) } }.sorted()
        }
        return strict + MCPLaunchRules.arguments(deny: deny + rules(.block), allow: rules(.allow) + appTools.automaticRules)
    }
}

/// A `claude` process's control channel.
@MainActor
private final class ClaudeConnectorControl: ConnectorControl {
    private let process: any MCPControlling
    private let end: () async -> Void

    init(_ process: any MCPControlling, stop: @escaping () async -> Void = {}) { (self.process, end) = (process, stop) }

    func status() async throws -> [MCPServerStatus] { try await process.mcpStatus() }
    func settledStatus() async throws -> [MCPServerStatus] { try await process.settledMCPStatus() }
    func signIn(_ server: String) async throws -> MCPAuthStart { try await process.authenticateMCP(server) }
    func reconnect(_ server: String) async throws { try await process.reconnectMCP(server) }
    func needsRestart(after error: any Error) -> Bool { false }
    func stop() async { await end() }

    /// The CLI takes the browser's callback itself: checks every 2 s, for up to 5 minutes, whether the server has connected.
    func followSignIn(_ server: String, wanted: () -> Bool, report: ([MCPServerStatus]) -> Void) async -> ConnectorSignInEnd {
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(2))
            guard wanted(), let list = try? await status() else { break }
            report(list)
            if let s = list.first(where: { $0.name == server }), s.state != .needsAuth, s.state != .pending { return .signedIn }
        }
        return .failed("Not signed in yet. Finish in the browser, then try again.")
    }
}
