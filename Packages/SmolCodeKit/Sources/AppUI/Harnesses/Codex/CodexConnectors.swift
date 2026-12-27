import AppCore
import Foundation
import Runners

/// Codex's MCP servers (ADR 0229): asked about over its app-server, switched and limited by a config that goes along with each thread's
/// start, changed by Codex in its own `config.toml`.
@MainActor
final class CodexConnectors: HarnessConnectors {
    private unowned let driver: CodexDriver
    /// The config's servers as a process last told them, by Account and folder: the app doesn't read Codex's config file.
    private var told: [String: [MCPServer]] = [:]

    init(driver: CodexDriver) { self.driver = driver }

    let traits = ConnectorTraits(
        readingIsFree: false, signsInWithHelper: true, listsChangesAtOnce: true, addScopes: [.user], removeScopes: [.user], transports: [.stdio, .http],
        projectFile: ".codex/config.toml", defaultPolicy: ("Default", "gearshape"),
        policyNote: "Choose when Codex may use these tools in Sessions started from this app. Default leaves it to Codex and its config: tools that only read run without asking. Bypass mode asks for nothing, but blocked tools stay blocked.",
        beforeStatus: "Codex’s connectors aren’t known until Refresh or the first message.",
        notLoaded: "it trusts a repo's servers once a Session has started here",
        intro: { "The MCP servers Codex loads in \($0). Adding, removing and signing out are done by Codex, in its own config.toml, and apply to every Session, here and in the terminal. The switches and the tools' permissions apply only here." })

    func storageKey(of id: SessionID) -> String { driver.accountKey(of: id).text }
    private func key(_ id: SessionID, _ folder: URL) -> String { storageKey(of: id) + ":" + folder.standardizedFileURL.path }

    func servers(of id: SessionID, in folder: URL) -> [MCPServer] { told[key(id, folder)] ?? [] }

    private func runner(_ id: SessionID) -> CodexRunner? {
        guard let runner = driver.context.runtimes[id]?.runner as? CodexRunner, runner.isProcessRunning, runner.threadID != nil else { return nil }
        return runner
    }

    func running(_ id: SessionID) -> (any ConnectorControl)? {
        guard let runner = runner(id), let folder = driver.context.runtimes[id]?.cwd else { return nil }
        return CodexConnectorControl(.session(runner, folder)) { [weak self, key = key(id, folder)] in self?.told[key] = $0 }
    }

    func startHelper(for id: SessionID, in folder: URL, services: RunnerServices) async throws -> (any ConnectorControl)? {
        let helper = try await CodexConnectorHelper.start(driver.launcher(services, home: driver.home(of: id)), in: folder)
        return CodexConnectorControl(.helper(helper)) { [weak self, key = key(id, folder)] in self?.told[key] = $0 }
    }

    /// A running thread's status has no tools of a server that's switched off, and not the blocked ones. They stay as they were last seen,
    /// or nothing could be allowed again.
    func complete(_ status: [MCPServerStatus], from last: [MCPServerStatus], choice: ConnectorChoice) -> [MCPServerStatus] {
        status.map { now in
            let before = last.first { $0.name == now.name }
            if now.state == .disabled, !choice.selection.includes(now.name), let before { return before }
            guard now.state == .connected else { return now }
            var now = now
            let missing = (choice.tools[now.name] ?? [:]).filter { tool, policy in policy == .block && !now.tools.contains { $0.name == tool } }.keys
            now.tools += missing.map { tool in before?.tools.first { $0.name == tool } ?? MCPTool(name: tool) }
            now.tools.sort { $0.name < $1.name }
            return now
        }
    }

    func change(_ change: MCPConfigCommand, for id: SessionID, in folder: URL, services: RunnerServices) async throws {
        let launcher = try driver.launcher(services, home: driver.home(of: id))
        switch change {
        case .logout(let server): try await (launcher as? SupervisedCodexLauncher)?.signOut(of: server, in: folder)
        // The user's own config is the only one Codex writes, whatever the scope says.
        case .add(let name, let config, _):
            let taken = driver.context.connectorChoice(for: id).known.map(\.name)
            told[key(id, folder)] = try await CodexConnectorEditor.add(name, config, taken: taken, in: folder, launcher: launcher)
        case .remove(let name, _):
            told[key(id, folder)] = try await CodexConnectorEditor.remove(name, in: folder, launcher: launcher)
        }
    }

    /// The running threads of the same Codex folder take it as they are. A Session with everything off restarts: a reload would show it a
    /// server that was just added.
    func serversChanged(for id: SessionID) async -> [SessionID] {
        let home = driver.home(of: id)
        var restart: [SessionID] = []
        for other in Array(driver.context.runtimes.keys) where driver.home(of: other) == home {
            guard let runner = runner(other) else { continue }
            if driver.context.connectorChoice(for: other).selection == .none { restart.append(other); continue }
            do { try await runner.reloadConnectors() } catch { restart.append(other) }
        }
        return restart
    }

    func signInFailure(_ error: any Error) -> String { "Couldn't start the sign-in: " + ((error as? CodexError)?.message ?? "\(error)") }

    /// What a Session's next start applies.
    static func rules(_ choice: ConnectorChoice) -> CodexConnectorRules {
        let plugins = choice.known.compactMap { server in server.pluginID.map { (server.name, $0) } }
        return CodexConnectorRules(selection: choice.selection, tools: choice.tools, plugins: Dictionary(plugins, uniquingKeysWith: { $1 }))
    }
}

/// A Session's Codex, or a helper.
@MainActor
private final class CodexConnectorControl: ConnectorControl {
    enum Process { case session(CodexRunner, URL), helper(CodexConnectorHelper) }
    private let process: Process
    private let told: ([MCPServer]) -> Void

    init(_ process: Process, told: @escaping ([MCPServer]) -> Void) { (self.process, self.told) = (process, told) }

    func status() async throws -> [MCPServerStatus] {
        let report: CodexConnectorReport? = switch process {
        case .session(let runner, let folder): try await runner.connectorReport(in: folder)
        case .helper(let helper): try await helper.report()
        }
        guard let report else { throw CodexError(method: "mcpServerStatus/list", message: "the Session has no thread yet") }
        told(report.servers)
        return report.status
    }
    func settledStatus() async throws -> [MCPServerStatus] { try await status() }

    func signIn(_ server: String) async throws -> MCPAuthStart {
        guard case .helper(let helper) = process else { throw CodexError(method: "mcpServer/oauth/login", message: "it takes a helper") }
        return try await helper.signIn(server)
    }

    func followSignIn(_ server: String, wanted: () -> Bool, report: ([MCPServerStatus]) -> Void) async -> ConnectorSignInEnd {
        guard case .helper(let helper) = process else { return .failed("It takes a helper.") }
        while wanted() {
            switch helper.signInEnd(server) {
            case .failed(let why)?: return .failed("Not signed in: \(why)")
            case .signedIn?:
                if let list = try? await status() { report(list) }
                return .signedIn
            case nil: try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return .failed("Cancelled.")
    }

    func reconnect(_ server: String) async throws {
        switch process {
        case .session(let runner, _): try await runner.reloadConnectors()
        case .helper(let helper): try await helper.reload()
        }
    }

    /// The thread was started with a rule for a server that's gone from the config since: every status and reload fails (codex-facts).
    func needsRestart(after error: any Error) -> Bool {
        guard case .session = process, let error = error as? CodexError else { return false }
        return error.message.contains("invalid transport")
    }

    func stop() async { if case .helper(let helper) = process { await helper.stop() } }
}
