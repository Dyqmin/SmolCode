import AppCore
import AppKit
import Foundation
import Runners

/// What the app last heard from `mcp_status` (ADRs 0129, 0133). Kept per folder and Account, saved to disk.
struct MCPStatusSnapshot: Equatable, Codable {
    var at: Date
    var servers: [MCPServerStatus]
    /// False when only the Account's shared part is known (claude.ai connectors, plugin servers) and not the
    /// folder's own config servers.
    var coversFolder = true
    func status(_ name: String) -> MCPServerStatus? { servers.first { $0.name == name } }
}

/// The statuses on disk (`mcp-status.json` in the app's support folder): names, states and tool lists only,
/// never a server's config.
struct MCPStatusArchive: Codable {
    var folders: [String: MCPStatusSnapshot] = [:]
    var accounts: [String: MCPStatusSnapshot] = [:]
}

/// A sign-in to one server (ADR 0129).
struct MCPSignIn: Equatable {
    enum Phase: Equatable {
        case starting
        /// The browser has the page. `callbackExpected`: the CLI notices the end itself; otherwise (claude.ai)
        /// the user says Done and the app reconnects.
        case waiting(url: URL, callbackExpected: Bool)
        case failed(String)
    }
    var phase: Phase
    /// Tells a stale poll from the current one.
    var token = UUID()
}

// MARK: Per-Session MCP (M2 step 31, ADRs 0093, 0129, 0130)

extension AppModel {
    /// Nil when the harness's MCP servers aren't set up here.
    func mcpFolder(_ id: SessionID) -> URL? {
        !has(.mcpSettings, id) ? nil : newSessions[id] ?? drafts[id]?.folder ?? runtimes[id]?.cwd ?? (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
    }

    /// The folder and Account a Session's MCP servers belong to (statuses and helpers are kept per key).
    func mcpKey(_ id: SessionID) -> String? {
        mcpFolder(id).map { "\(account(of: id).id ?? 0):" + $0.standardizedFileURL.path }
    }

    /// Servers the CLI would load for this Session's folder from its config files (user, local and project
    /// scope). Cached for a few seconds per folder: the top bar's MCP menu asks on every redraw, and
    /// ~/.claude.json can be large.
    func mcpServers(for id: SessionID) -> [MCPServer] {
        guard let folder = mcpFolder(id), let key = mcpKey(id) else { return [] }
        if let hit = mcpServerCache[key], Date().timeIntervalSince(hit.at) < 5 { return hit.servers }
        let servers = MCPDiscovery.servers(claudeJSON: claudeJSON(of: id), folder: folder,
                                           settings: MCPDiscovery.settingsFiles(configFolder: account(of: id).config.folder, folder: folder))
        mcpServerCache[key] = (Date(), servers)
        return servers
    }

    /// The status shown for a Session: its folder's last status, with the Account's shared part (claude.ai
    /// connectors, plugin servers) from whichever folder answered more recently (ADR 0133).
    func mcpStatus(for id: SessionID) -> MCPStatusSnapshot? {
        guard let key = mcpKey(id) else { return nil }
        let folder = mcpStatuses[key]
        let shared = mcpAccountStatuses[account(of: id).id ?? 0]
        guard let folder else { return shared.map { MCPStatusSnapshot(at: $0.at, servers: $0.servers, coversFolder: false) } }
        guard let shared, shared.at > folder.at else { return folder }
        return MCPStatusSnapshot(at: shared.at, servers: folder.servers.filter { $0.origin == .config } + shared.servers)
    }

    /// Keeps a status: the folder's whole list, and its shared part for every folder of the Account. Saved.
    func recordMCPStatus(_ list: [MCPServerStatus], for id: SessionID) {
        guard let key = mcpKey(id) else { return }
        let now = Date()
        mcpStatuses[key] = MCPStatusSnapshot(at: now, servers: list)
        mcpAccountStatuses[account(of: id).id ?? 0] = MCPStatusSnapshot(at: now, servers: list.filter { $0.origin != .config })
        saveMCPStatuses()
    }

    var mcpStatusFile: URL { paths.support.appending(path: "mcp-status.json") }

    func loadMCPStatuses() {
        guard let data = try? Data(contentsOf: mcpStatusFile),
              let archive = try? JSONDecoder().decode(MCPStatusArchive.self, from: data) else { return }
        mcpStatuses = archive.folders
        mcpAccountStatuses = Dictionary(uniqueKeysWithValues: archive.accounts.compactMap { k, v in Int64(k).map { ($0, v) } })
    }

    private func saveMCPStatuses() {
        let archive = MCPStatusArchive(folders: mcpStatuses,
                                       accounts: Dictionary(uniqueKeysWithValues: mcpAccountStatuses.map { (String($0.key), $0.value) }))
        guard let data = try? JSONEncoder().encode(archive) else { return }
        try? FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true)
        try? data.write(to: mcpStatusFile, options: .atomic)
    }

    /// Once a Session's Claude has started: its status, after its servers settle. Spawns nothing.
    func readMCPStatusAtStart(_ id: SessionID) async {
        guard let rt = runtimes[id], rt.runner.isProcessRunning,
              let list = try? await rt.claude?.settledMCPStatus() else { return }
        recordMCPStatus(list, for: id)
    }

    /// The folder's switches (ADR 0135): one choice per folder and Account, shared by every Session there. All on
    /// when none was saved.
    func mcpSelection(for id: SessionID) -> MCPSelection {
        _ = mcpVersion
        guard let key = mcpKey(id), let json = mcpFolderSelections[key],
              let sel = try? JSONDecoder().decode(MCPSelection.self, from: Data(json.utf8)) else { return .all }
        return sel
    }

    /// Servers the last status says Claude can't use (they wait for a sign-in, or failed).
    func mcpUnavailable(for id: SessionID) -> [String] {
        mcpStatus(for: id)?.servers.filter(\.isUnavailable).map(\.name) ?? []
    }

    /// The flags for the next spawn of this Session: the folder's switches (ADR 0135), servers known to
    /// need a sign-in or to have failed (ADR 0131), and the per-tool permissions (ADR 0132).
    func mcpArguments(for id: SessionID, appTools: AppToolRegistry = AppToolRegistry(servers: [])) -> [String] {
        let selection = mcpSelection(for: id)
        var strict = selection.strictArguments
        // App tools (ADR 0142) are declared inline; they survive `--strict-mcp-config`, so with every Connector
        // off they're the only server.
        if !appTools.isEmpty {
            strict = ["--mcp-config", appTools.mcpConfig] + (selection == .none ? ["--strict-mcp-config"] : [])
        }
        var deny = selection.excludedServers.map(MCPServer.toolPattern)
        if selection != .none { deny += mcpUnavailable(for: id).map(MCPServer.toolPattern) }
        let policies = mcpToolPolicies(account: account(of: id).id ?? 0)
        deny += policies.filter { $0.value == .block }.keys.sorted()
        let allow = policies.filter { $0.value == .allow }.keys.sorted() + appTools.automaticRules
        return strict + MCPLaunchRules.arguments(deny: deny, allow: allow)
    }

    // MARK: App tools (ADR 0142)

    /// The Settings switch for the Next step card's `wrap_up` (on unless turned off).
    static let nextStepToolKey = "nextStepTool"

    private var offersNextStep: Bool { defaults.object(forKey: Self.nextStepToolKey) as? Bool ?? true }

    /// The App tools this Session is served from its process's next start, Codex's too (ADR 0215).
    func appTools(for id: SessionID) -> AppToolRegistry {
        .standard(nextStep: offersNextStep,
                  pullRequestStatus: { [weak self] url in await self?.pullRequestReport(id, url: url) ?? "{}" },
                  nestedSessions: nestedTools(for: id))
    }

    /// `get_status`'s answer (ADRs 0178, 0181): the Session's PRs, asked about now; `url` names one of them.
    func pullRequestReport(_ id: SessionID, url: String? = nil) async -> String {
        // The PR may be from the command just before this call: its line is written, but maybe not indexed yet.
        _ = try? await indexer.consume(id)
        if !has(.recordsBranch, id) { noteBranch(of: id) }
        await pullRequests.refreshNow(id)
        let items = pullRequests.bySession[id.rawValue] ?? []
        let problem = items.lazy.compactMap { self.pullRequests.problems[$0.host] }.first
            ?? pullRequests.problems["github.com"]
        return PullRequestReport.text(items, url: url, problem: problem)
    }

    // MARK: Tool permissions (ADR 0132)

    private func policyKey(_ account: Int64, _ server: String, _ tool: String) -> String { "\(account)|\(server)|\(tool)" }

    /// The Account's chosen policies as permission rules (`mcp__server__tool`) → policy.
    func mcpToolPolicies(account: Int64) -> [String: MCPToolPolicy] {
        var out: [String: MCPToolPolicy] = [:]
        for (key, raw) in mcpToolPolicyStore {
            let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == String(account), let policy = MCPToolPolicy(rawValue: raw) else { continue }
            out[MCPTool.rule(server: parts[1], tool: parts[2])] = policy
        }
        return out
    }

    func mcpToolPolicy(_ server: String, _ tool: String, for id: SessionID) -> MCPToolPolicy {
        mcpToolPolicyStore[policyKey(account(of: id).id ?? 0, server, tool)].flatMap(MCPToolPolicy.init) ?? .ask
    }

    /// Sets the policy of some tools of a server. An idle process of the Session restarts with it; other
    /// Sessions pick it up when they next start.
    func setMCPToolPolicy(_ policy: MCPToolPolicy, server: String, tools: [String], for id: SessionID) async {
        let account = account(of: id).id ?? 0
        for tool in tools { mcpToolPolicyStore[policyKey(account, server, tool)] = policy == .ask ? nil : policy.rawValue }
        defaults.set(mcpToolPolicyStore, forKey: "mcpToolPolicies")
        if let rt = runtimes[id], rt.runner.isProcessRunning, rt.runner.currentState == .idle {
            await rt.runner.shutdown()
            services.pool.remove(id)
            restartForRemoteControl(id)
        }
    }

    /// The Sessions of this app running in the same folder and Account as `id`, `id` included.
    private func mcpSiblings(_ id: SessionID) -> [SessionID] {
        guard let key = mcpKey(id) else { return [id] }
        let ids = Set(runtimes.keys).union(terminals.keys).union([id])
        return ids.filter { mcpKey($0) == key }
    }

    /// Whether a change waits for a start: some Session in the folder has Claude running (a turn, an open
    /// terminal).
    func mcpChangeIsPending(_ id: SessionID) -> Bool {
        mcpSiblings(id).contains { runtimes[$0]?.runner.isProcessRunning == true || terminals[$0]?.isProcessRunning == true }
    }

    /// Saves the folder's switches. Idle headless processes in the folder are stopped so their next turn starts
    /// with them; busy ones and open terminals pick them up on their next start.
    func setMCPSelection(_ selection: MCPSelection, for id: SessionID) async {
        guard let key = mcpKey(id) else { return }
        mcpFolderSelections[key] = selection == .all ? nil : (try? JSONEncoder().encode(selection)).map { String(decoding: $0, as: UTF8.self) }
        defaults.set(mcpFolderSelections, forKey: "mcpFolderSelections")
        mcpVersion += 1
        for other in mcpSiblings(id) {
            guard let rt = runtimes[other], rt.runner.isProcessRunning, rt.runner.currentState == .idle else { continue }
            await rt.runner.shutdown()
            services.pool.remove(other)
            restartForRemoteControl(other)
        }
    }

    // MARK: Status and sign-in (ADR 0129)

    /// The Session's running headless process, else a helper already started for the folder, else (only when
    /// `start`) a new helper. Viewing never starts one (principle 1).
    private func mcpController(_ id: SessionID, start: Bool) async throws -> (any MCPControlling)? {
        if let claude = runtimes[id]?.claude, claude.isProcessRunning { return claude }
        guard let key = mcpKey(id), let folder = mcpFolder(id) else { return nil }
        if let helper = mcpHelpers[key] { return helper }
        guard start else { return nil }
        let services = await readyServices()
        guard let executable = services.executable else { return nil }
        let helper = try await MCPHelperProcess.start(supervisor: services.supervisor, executable: executable,
                                                      cwd: folder, environment: services.environment.values, accountEnvironment: account(of: id).config.environment)
        mcpHelpers[key] = helper
        return helper
    }

    /// After a turn: ask the Session's process, at most once a minute, so the next spawn knows which servers
    /// need a sign-in. Spawns nothing.
    func noteTurnEndedForMCP(_ id: SessionID) async {
        if let at = mcpStatus(for: id)?.at, Date().timeIntervalSince(at) < 60 { return }
        await refreshMCPStatusIfRunning(id)
    }

    /// The popover opened: ask a process that runs anyway. Spawns nothing.
    func refreshMCPStatusIfRunning(_ id: SessionID) async {
        guard let key = mcpKey(id), let controller = try? await mcpController(id, start: false),
              let list = try? await controller.mcpStatus() else { return }
        recordMCPStatus(list, for: id)
    }

    /// The Check button: the status from the running process, or from a helper started for it and stopped after.
    func checkMCPStatus(_ id: SessionID) async {
        guard let key = mcpKey(id), !mcpChecking.contains(key) else { return }
        mcpChecking.insert(key)
        defer { mcpChecking.remove(key) }
        do {
            guard let controller = try await mcpController(id, start: true) else { return }
            recordMCPStatus(try await controller.settledMCPStatus(), for: id)
        } catch {
            processStatus = "Couldn't check the MCP servers: \(error)"
        }
        await releaseMCPHelperIfDone(key)
    }

    func mcpSignIn(_ name: String, for id: SessionID) -> MCPSignIn? {
        mcpKey(id).flatMap { mcpSignIns[$0 + "\n" + name] }
    }

    /// Sign in: `mcp_authenticate`, then the page opens in the browser. An OAuth server is watched until it
    /// connects (the CLI takes the browser's callback itself); a claude.ai connector waits for Done.
    func signInMCP(_ name: String, for id: SessionID) async {
        guard let key = mcpKey(id) else { return }
        let slot = key + "\n" + name
        var signIn = MCPSignIn(phase: .starting)
        mcpSignIns[slot] = signIn
        do {
            guard let controller = try await mcpController(id, start: true) else { mcpSignIns[slot] = nil; return }
            let start = try await controller.authenticateMCP(name)
            signIn.phase = .waiting(url: start.url, callbackExpected: start.callbackExpected)
            mcpSignIns[slot] = signIn
            NSWorkspace.shared.open(start.url)
            if start.callbackExpected { await watchSignIn(name, id: id, key: key, token: signIn.token) }
        } catch {
            mcpSignIns[slot] = MCPSignIn(phase: .failed(Self.signInFailure(error)))
            await releaseMCPHelperIfDone(key)
        }
    }

    /// Checks every 2 s, for up to 5 minutes, whether the server has connected.
    private func watchSignIn(_ name: String, id: SessionID, key: String, token: UUID) async {
        let slot = key + "\n" + name
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(2))
            guard mcpSignIns[slot]?.token == token else { return }  // cancelled or replaced
            guard let controller = try? await mcpController(id, start: false),
                  let list = try? await controller.mcpStatus() else { break }
            recordMCPStatus(list, for: id)
            if let s = list.first(where: { $0.name == name }), s.state != .needsAuth, s.state != .pending {
                mcpSignIns[slot] = nil
                await releaseMCPHelperIfDone(key)
                return
            }
        }
        guard mcpSignIns[slot]?.token == token else { return }
        mcpSignIns[slot] = MCPSignIn(phase: .failed("Not signed in yet. Finish in the browser, then try again."))
        await releaseMCPHelperIfDone(key)
    }

    /// Done (claude.ai connectors): reconnect the server and read its status.
    func finishMCPSignIn(_ name: String, for id: SessionID) async {
        guard let key = mcpKey(id) else { return }
        let slot = key + "\n" + name
        do {
            if let controller = try await mcpController(id, start: false) {
                try await controller.reconnectMCP(name)
                let list = try await controller.settledMCPStatus()
                recordMCPStatus(list, for: id)
                if list.first(where: { $0.name == name })?.state == .needsAuth {
                    mcpSignIns[slot] = MCPSignIn(phase: .failed("Still not signed in. Finish on claude.ai, then try again."))
                } else {
                    mcpSignIns[slot] = nil
                }
            } else {
                mcpSignIns[slot] = nil
            }
        } catch {
            mcpSignIns[slot] = MCPSignIn(phase: .failed(Self.signInFailure(error)))
        }
        await releaseMCPHelperIfDone(key)
    }

    func cancelMCPSignIn(_ name: String, for id: SessionID) async {
        guard let key = mcpKey(id) else { return }
        mcpSignIns[key + "\n" + name] = nil
        await releaseMCPHelperIfDone(key)
    }

    /// Stops the folder's helper once nothing waits on it.
    private func releaseMCPHelperIfDone(_ key: String) async {
        let waiting = mcpSignIns.contains { slot, signIn in
            guard slot.hasPrefix(key + "\n") else { return false }
            if case .failed = signIn.phase { return false }
            return true
        }
        guard !waiting, !mcpChecking.contains(key), let helper = mcpHelpers.removeValue(forKey: key) else { return }
        await helper.stop()
    }

    /// The app is quitting: stop every helper.
    func stopMCPHelpers() async {
        let helpers = mcpHelpers.values
        mcpHelpers = [:]
        for helper in helpers { await helper.stop() }
    }

    static func signInFailure(_ error: Error) -> String {
        let text = "\(error)"
        if text.contains("dynamic client registration") || text.contains("registration_unavailable") {
            return "This server's sign-in doesn't accept Claude Code as a client. It needs a client ID set in its config."
        }
        return "Couldn't start the sign-in: " + text
    }

    /// Refresh tools list: `mcp_reconnect`, then the status again (the running process, or a helper).
    func refreshMCPServer(_ name: String, for id: SessionID) async {
        guard let key = mcpKey(id) else { return }
        mcpChecking.insert(key)
        defer { mcpChecking.remove(key) }
        do {
            guard let controller = try await mcpController(id, start: true) else { return }
            try await controller.reconnectMCP(name)
            recordMCPStatus(try await controller.settledMCPStatus(), for: id)
        } catch {
            processStatus = "Couldn't refresh \(name): \(error)"
        }
        await releaseMCPHelperIfDone(key)
    }

    /// Where claude.ai connectors are disconnected: the CLI can't do it locally (`mcp_clear_auth` refuses
    /// `claudeai-proxy`, cli-facts), and its own TUI sends people there too.
    static let claudeAIConnectorsURL = URL(string: "https://claude.ai/settings/connectors")!

    /// Disconnect: a claude.ai connector opens claude.ai's connector settings; any other server forgets its
    /// sign-in with `claude mcp logout`. Returns the CLI's error, or nil.
    func disconnectMCP(_ status: MCPServerStatus, for id: SessionID) async -> String? {
        if status.origin == .claudeAI {
            NSWorkspace.shared.open(Self.claudeAIConnectorsURL)
            return nil
        }
        return await runMCPConfig(.logout(name: status.name), for: id)
    }

    // MARK: Editor (ADR 0130)

    /// Runs `claude mcp …` in the Session's folder under its Account, then re-reads the config. Returns the
    /// CLI's error, or nil.
    func runMCPConfig(_ command: MCPConfigCommand, for id: SessionID) async -> String? {
        let services = await readyServices()
        guard let folder = mcpFolder(id), let executable = services.executable else { return "Claude Code isn't available." }
        do {
            _ = try await command.run(supervisor: services.supervisor, executable: executable, cwd: folder,
                                      environment: services.environment.values, accountEnvironment: account(of: id).config.environment)
        } catch {
            return "\(error)"
        }
        if let key = mcpKey(id) {
            mcpServerCache[key] = nil
            if case .logout(let name) = command, var snapshot = mcpStatuses[key],
               let i = snapshot.servers.firstIndex(where: { $0.name == name }) {
                snapshot.servers[i].state = .needsAuth  // until the next check says otherwise
                mcpStatuses[key] = snapshot
            }
        }
        mcpVersion += 1
        return nil
    }
}
