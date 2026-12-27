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
    /// The harness's own part of it; nil: its MCP servers aren't set up here.
    func connectors(of id: SessionID) -> (any HarnessConnectors)? { driver(of: id).connectors }

    /// Nil when the harness's MCP servers aren't set up here.
    func mcpFolder(_ id: SessionID) -> URL? {
        connectors(of: id) == nil ? nil : newSessions[id] ?? drafts[id]?.folder ?? runtimes[id]?.cwd ?? (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
    }

    /// The harness's Account a Session's choices and statuses are kept under, as stored.
    private func connectorAccount(_ id: SessionID) -> String { connectors(of: id)?.storageKey(of: account(of: id)) ?? "" }

    /// Whose servers a Session has now. Work that waits takes it when it starts.
    func connectorPlace(of id: SessionID) -> ConnectorPlace? {
        guard let connectors = connectors(of: id), let folder = mcpFolder(id) else { return nil }
        return ConnectorPlace(session: id, folder: folder, account: account(of: id), connectors: connectors)
    }

    /// The folder and Account a Session's MCP servers belong to (statuses and helpers are kept per key).
    func mcpKey(_ id: SessionID) -> String? { connectorPlace(of: id)?.key }

    /// The servers in the config files, as far as they're known without a process.
    func mcpServers(for id: SessionID) -> [MCPServer] {
        connectorPlace(of: id).map { $0.connectors.servers(at: $0) } ?? []
    }

    /// The status shown for a Session: its folder's last status, with the Account's shared part (claude.ai
    /// connectors, plugin servers) from whichever folder answered more recently (ADR 0133).
    func mcpStatus(for id: SessionID) -> MCPStatusSnapshot? {
        connectorPlace(of: id).flatMap(mcpStatus)
    }

    private func mcpStatus(at place: ConnectorPlace) -> MCPStatusSnapshot? {
        let folder = mcpStatuses[place.key]
        let shared = mcpAccountStatuses[place.accountKey]
        guard let folder else { return shared.map { MCPStatusSnapshot(at: $0.at, servers: $0.servers, coversFolder: false) } }
        guard let shared, shared.at > folder.at else { return folder }
        return MCPStatusSnapshot(at: shared.at, servers: folder.servers.filter { $0.origin == .config } + shared.servers)
    }

    /// Keeps a status: the folder's whole list, and its shared part for every folder of the Account. Saved.
    func recordMCPStatus(_ status: [MCPServerStatus], at place: ConnectorPlace) {
        let choice = connectorChoice(at: place)
        let list = place.connectors.complete(status, from: choice.known, choice: choice)
        let now = Date()
        mcpStatuses[place.key] = MCPStatusSnapshot(at: now, servers: list)
        mcpAccountStatuses[place.accountKey] = MCPStatusSnapshot(at: now, servers: list.filter { $0.origin != .config })
        saveMCPStatuses()
    }

    var mcpStatusFile: URL { paths.support.appending(path: "mcp-status.json") }

    func loadMCPStatuses() {
        guard let data = try? Data(contentsOf: mcpStatusFile),
              let archive = try? JSONDecoder().decode(MCPStatusArchive.self, from: data) else { return }
        mcpStatuses = archive.folders
        mcpAccountStatuses = archive.accounts
    }

    private func saveMCPStatuses() {
        let archive = MCPStatusArchive(folders: mcpStatuses, accounts: mcpAccountStatuses)
        guard let data = try? JSONEncoder().encode(archive) else { return }
        try? FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true)
        try? data.write(to: mcpStatusFile, options: .atomic)
    }

    /// Once a Session's process has started: its status, after its servers settle. One that would start servers for it is asked only
    /// while the folder's status isn't known.
    func readMCPStatusAtStart(_ id: SessionID) async {
        guard let place = connectorPlace(of: id), place.connectors.traits.readingIsFree || mcpStatuses[place.key] == nil,
              let list = try? await place.connectors.running(id)?.settledStatus() else { return }
        recordMCPStatus(list, at: place)
    }

    /// The folder's switches (ADR 0135): one choice per folder and Account, shared by every Session there. All on
    /// when none was saved.
    func mcpSelection(for id: SessionID) -> MCPSelection {
        _ = mcpVersion
        return connectorPlace(of: id).map(mcpSelection) ?? .all
    }

    private func mcpSelection(at place: ConnectorPlace) -> MCPSelection {
        guard let json = mcpFolderSelections[place.key],
              let sel = try? JSONDecoder().decode(MCPSelection.self, from: Data(json.utf8)) else { return .all }
        return sel
    }

    /// What the Session's next start applies: the folder's switches (ADR 0135) and the tools' permissions (ADR 0132).
    func connectorChoice(for id: SessionID) -> ConnectorChoice {
        connectorPlace(of: id).map(connectorChoice) ?? ConnectorChoice(tools: mcpToolPolicies(of: connectorAccount(id)))
    }

    private func connectorChoice(at place: ConnectorPlace) -> ConnectorChoice {
        ConnectorChoice(selection: mcpSelection(at: place), tools: mcpToolPolicies(of: place.accountKey), known: mcpStatus(at: place)?.servers ?? [])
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

    private func policyKey(_ id: SessionID, _ server: String, _ tool: String) -> String { "\(connectorAccount(id))|\(server)|\(tool)" }

    /// The Account's chosen policies, by server and tool.
    private func mcpToolPolicies(of account: String) -> [String: [String: MCPToolPolicy]] {
        var out: [String: [String: MCPToolPolicy]] = [:]
        for (key, raw) in mcpToolPolicyStore {
            let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == account, let policy = MCPToolPolicy(rawValue: raw) else { continue }
            out[parts[1], default: [:]][parts[2]] = policy
        }
        return out
    }

    func mcpToolPolicy(_ server: String, _ tool: String, for id: SessionID) -> MCPToolPolicy {
        mcpToolPolicyStore[policyKey(id, server, tool)].flatMap(MCPToolPolicy.init) ?? .ask
    }

    /// Sets the policy of some tools of a server. An idle process of the Session restarts with it; other
    /// Sessions pick it up when they next start.
    func setMCPToolPolicy(_ policy: MCPToolPolicy, server: String, tools: [String], for id: SessionID) async {
        for tool in tools { mcpToolPolicyStore[policyKey(id, server, tool)] = policy == .ask ? nil : policy.rawValue }
        defaults.set(mcpToolPolicyStore, forKey: "mcpToolPolicies")
        await stopIdleProcess(of: id)
    }

    /// The Sessions of this app running in the same folder and Account as `id`, `id` included.
    private func mcpSiblings(_ id: SessionID) -> [SessionID] {
        guard let key = mcpKey(id) else { return [id] }
        let ids = Set(runtimes.keys).union(terminals.keys).union([id])
        return ids.filter { mcpKey($0) == key }
    }

    /// Whether a change waits for a start: some Session in the folder has a process running (a turn, an open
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
        for other in mcpSiblings(id) { await stopIdleProcess(of: other) }
    }

    // MARK: Status and sign-in (ADR 0129)

    /// The Session's running process, else a helper already started for the folder, else (only when `start`) a new helper. Viewing never
    /// starts one (principle 1). `helper`: never the Session's own.
    private func mcpController(_ place: ConnectorPlace, start: Bool, helper wantsHelper: Bool = false) async throws -> (any ConnectorControl)? {
        if !wantsHelper, let running = place.connectors.running(place.session) { return running }
        let key = place.key
        if let helper = mcpHelpers[key] { return helper }
        guard start, let helper = try await place.connectors.startHelper(at: place, services: await readyServices()) else { return nil }
        // Another click may have started one meanwhile.
        if let first = mcpHelpers[key] {
            await helper.stop()
            return first
        }
        mcpHelpers[key] = helper
        return helper
    }

    /// After a turn: ask the Session's process, at most once a minute, so the next spawn knows which servers
    /// need a sign-in. Spawns nothing.
    func noteTurnEndedForMCP(_ id: SessionID) async {
        if let at = mcpStatus(for: id)?.at, Date().timeIntervalSince(at) < 60 { return }
        await refreshMCPStatusIfRunning(id)
    }

    /// The popover opened: ask a process that runs anyway, if that starts nothing.
    func refreshMCPStatusIfRunning(_ id: SessionID) async {
        guard let place = connectorPlace(of: id), place.connectors.traits.readingIsFree, let controller = try? await mcpController(place, start: false),
              let list = try? await controller.status() else { return }
        recordMCPStatus(list, at: place)
    }

    /// The Check button: the status from the running process, or from a helper started for it and stopped after.
    func checkMCPStatus(_ id: SessionID) async {
        if let place = connectorPlace(of: id) { await checkMCPStatus(at: place) }
    }

    private func checkMCPStatus(at place: ConnectorPlace) async {
        guard !mcpChecking.contains(place.key) else { return }
        let key = place.key
        mcpChecking.insert(key)
        // What the last try said.
        if processStatus?.hasPrefix("Couldn't refresh") == true || processStatus?.hasPrefix("Couldn't check the MCP") == true { processStatus = nil }
        do {
            guard let controller = try await mcpController(place, start: true) else { mcpChecking.remove(key); return }
            do { recordMCPStatus(try await controller.settledStatus(), at: place) } catch where controller.needsRestart(after: error) {
                guard await stopIdleProcess(of: place.session) else {
                    processStatus = "Couldn't refresh: a server this Session was started without has been removed. Refresh again once \(place.account.harness.agentName) is done and no command runs."
                    mcpChecking.remove(key)
                    return
                }
                // The next message starts it anew. Until then a helper tells.
                if let helper = try await mcpController(place, start: true) { recordMCPStatus(try await helper.settledStatus(), at: place) }
            }
        } catch {
            processStatus = "Couldn't check the MCP servers: \(error)"
        }
        mcpChecking.remove(key)  // or the helper would count as still in use
        await releaseMCPHelperIfDone(key)
    }

    func mcpSignIn(_ name: String, for id: SessionID) -> MCPSignIn? {
        mcpKey(id).flatMap { mcpSignIns[$0 + "\n" + name] }
    }

    /// Sign in: the page opens in the browser. A server whose sign-in comes back to the harness is followed to its end; a claude.ai
    /// connector waits for Done.
    func signInMCP(_ name: String, for id: SessionID) async {
        guard let place = connectorPlace(of: id) else { return }
        let key = place.key, slot = key + "\n" + name
        var signIn = MCPSignIn(phase: .starting)
        mcpSignIns[slot] = signIn
        do {
            guard let controller = try await mcpController(place, start: true, helper: place.connectors.traits.signsInWithHelper)
            else { mcpSignIns[slot] = nil; return }
            let start = try await controller.signIn(name)
            // Cancelled meanwhile, which may have stopped the helper.
            guard mcpSignIns[slot]?.token == signIn.token else { return await releaseMCPHelperIfDone(key) }
            signIn.phase = .waiting(url: start.url, callbackExpected: start.callbackExpected)
            mcpSignIns[slot] = signIn
            NSWorkspace.shared.open(start.url)
            if start.callbackExpected { await followSignIn(name, controller, at: place, token: signIn.token) }
        } catch {
            guard mcpSignIns[slot]?.token == signIn.token else { return }  // cancelled, which stops the helper
            mcpSignIns[slot] = MCPSignIn(phase: .failed(place.connectors.signInFailure(error)))
            await releaseMCPHelperIfDone(key)
        }
    }

    private func followSignIn(_ name: String, _ controller: any ConnectorControl, at place: ConnectorPlace, token: UUID) async {
        let key = place.key, slot = key + "\n" + name
        let end = await controller.followSignIn(name, wanted: { mcpSignIns[slot]?.token == token }, report: { recordMCPStatus($0, at: place) })
        guard mcpSignIns[slot]?.token == token else { return }  // cancelled or replaced
        switch end {
        case .signedIn:
            mcpSignIns[slot] = nil
            await connectorsChanged(at: place)
        case .failed(let why): mcpSignIns[slot] = MCPSignIn(phase: .failed(why))
        }
        await releaseMCPHelperIfDone(key)
    }

    /// The Account's running Sessions learn that a server or a sign-in changed. Ones that can't take it as they run restart if they're idle.
    private func connectorsChanged(at place: ConnectorPlace) async {
        for other in await place.connectors.serversChanged(for: place.account) { await stopIdleProcess(of: other) }
    }

    /// Done (claude.ai connectors): reconnect the server and read its status.
    func finishMCPSignIn(_ name: String, for id: SessionID) async {
        guard let place = connectorPlace(of: id) else { return }
        let key = place.key, slot = key + "\n" + name
        do {
            if let controller = try await mcpController(place, start: false) {
                try await controller.reconnect(name)
                let list = try await controller.settledStatus()
                recordMCPStatus(list, at: place)
                if list.first(where: { $0.name == name })?.state == .needsAuth {
                    mcpSignIns[slot] = MCPSignIn(phase: .failed("Still not signed in. Finish on claude.ai, then try again."))
                } else {
                    mcpSignIns[slot] = nil
                }
            } else {
                mcpSignIns[slot] = nil
            }
        } catch {
            mcpSignIns[slot] = MCPSignIn(phase: .failed(place.connectors.signInFailure(error)))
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

    /// Refresh tools list: reconnects, then the status again (the running process, or a helper).
    func refreshMCPServer(_ name: String, for id: SessionID) async {
        guard let place = connectorPlace(of: id) else { return }
        let key = place.key
        mcpChecking.insert(key)
        do {
            guard let controller = try await mcpController(place, start: true) else { mcpChecking.remove(key); return }
            try await controller.reconnect(name)
            recordMCPStatus(try await controller.settledStatus(), at: place)
        } catch {
            processStatus = "Couldn't refresh \(name): \(error)"
        }
        mcpChecking.remove(key)
        await releaseMCPHelperIfDone(key)
    }

    /// Where claude.ai connectors are disconnected: the CLI can't do it locally (`mcp_clear_auth` refuses
    /// `claudeai-proxy`, cli-facts), and its own TUI sends people there too.
    static let claudeAIConnectorsURL = URL(string: "https://claude.ai/settings/connectors")!

    /// Disconnect: a claude.ai connector opens claude.ai's connector settings; any other server forgets its
    /// sign-in through the harness. Returns its error, or nil.
    func disconnectMCP(_ status: MCPServerStatus, for id: SessionID) async -> String? {
        if status.origin == .claudeAI {
            NSWorkspace.shared.open(Self.claudeAIConnectorsURL)
            return nil
        }
        return await runMCPConfig(.logout(name: status.name), for: id)
    }

    // MARK: Editor (ADR 0130)

    /// A server of the user's own is there, or gone, in every folder of the Account.
    private func listConnectorChange(_ command: MCPConfigCommand, account: String) {
        for (key, var snapshot) in mcpStatuses where key.hasPrefix(account + ":") {
            switch command {
            case .add(let name, _, let scope):
                snapshot.servers.append(MCPServerStatus(name: name, state: .other("Not checked yet"), origin: .config, scope: scope.rawValue))
            case .remove(let name, _): snapshot.servers.removeAll { $0.name == name && $0.origin == .config }
            case .logout: break
            }
            mcpStatuses[key] = snapshot
        }
        saveMCPStatuses()
    }

    /// Has the harness change its own config, in the Session's folder and Account. Returns its error, or nil.
    func runMCPConfig(_ command: MCPConfigCommand, for id: SessionID) async -> String? {
        guard let place = connectorPlace(of: id) else { return "\(agentName(id)) isn't available." }
        let connectors = place.connectors, key = place.key
        do {
            let services = await readyServices()
            try await connectors.change(command, at: place, known: mcpStatus(at: place)?.servers ?? [], services: services)
        } catch { return "\(error)" }
        if case .logout(let name) = command, var snapshot = mcpStatuses[key],
           let i = snapshot.servers.firstIndex(where: { $0.name == name }) {
            snapshot.servers[i].state = .needsAuth  // until the next check says otherwise
            mcpStatuses[key] = snapshot
        }
        if connectors.traits.listsChangesAtOnce { listConnectorChange(command, account: place.accountKey) }
        mcpVersion += 1
        await connectorsChanged(at: place)
        if connectors.traits.listsChangesAtOnce, case .add = command { Task { await checkMCPStatus(at: place) } }
        return nil
    }
}
