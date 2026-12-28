import AppCore
import AppKit
import Foundation
import Observation
import Runners

/// The Connectors (MCP servers; ADRs 0093, 0130, 0135, 0229): each folder's last status, switches and sign-ins, the tools' permissions, and the
/// helper processes a click started. It knows a Session only as a `ConnectorPlace`; which one is shown is the caller's to say.
@MainActor @Observable
final class ConnectorStore {
    /// What it needs of the app, given once the app is there.
    struct Needs {
        /// Nil: the app is gone.
        /// Ready to run that harness's CLI.
        var services: (Harness) async -> RunnerServices?
        /// The Sessions running in the same folder and Account, the place's own included.
        var sessions: (ConnectorPlace) -> [SessionID]
        /// False: it works, and goes on as it was.
        var stopIdleProcess: (SessionID) async -> Bool
        /// The app's status line.
        var message: () -> String?
        var show: (String?) -> Void
    }

    /// Bumped when a folder's switches or a harness's config change (the toolbar menu re-reads them).
    private(set) var version = 0
    /// The last status seen per folder and Account (`ConnectorPlace.key`), with when (ADR 0135). Never the config.
    private(set) var statuses: [String: MCPStatusSnapshot] = [:]
    /// The Account-wide part of the last status (claude.ai connectors, plugin servers), by Account (ADR 0135).
    private(set) var accountStatuses: [String: MCPStatusSnapshot] = [:]
    /// Folders whose status is being checked.
    /// How many checks and refreshes of each are under way: they share its helper.
    private(set) var checking: [String: Int] = [:]
    /// Sign-ins in progress or failed, by folder and Account + server name.
    private(set) var signIns: [String: MCPSignIn] = [:]
    /// Per-tool permissions (ADR 0135), `"<account>|<server>|<tool>"` → `MCPToolPolicy` raw value. App-owned (defaults key
    /// `mcpToolPolicies`); applied at each start, never written to a harness's config.
    private(set) var policies: [String: String]
    /// Each folder's switches (ADR 0135): its key → `MCPSelection` JSON; absent means all on.
    private(set) var selections: [String: String]
    /// The editor's Session (`/mcp`, the popover's Manage…; ADR 0130).
    var editor: MCPEditorRequest?

    /// Helper processes started by a click (Refresh, Connect) for folders with no running Session process.
    @ObservationIgnored private(set) var helpers: [String: any ConnectorControl] = [:]
    /// Those on their way, which may have a process already.
    @ObservationIgnored private var startingHelpers: [UUID: Task<Void, any Error>] = [:]
    /// The app is quitting: no helper starts any more.
    @ObservationIgnored private var isClosing = false
    @ObservationIgnored var needs: Needs!
    /// Shows a page in the browser.
    @ObservationIgnored var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let file: URL

    /// `readsStatuses`: false leaves the ones on disk alone.
    init(defaults: UserDefaults, support: URL, readsStatuses: Bool) {
        self.defaults = defaults
        file = support.appending(path: "mcp-status.json")
        policies = defaults.dictionary(forKey: "mcpToolPolicies") as? [String: String] ?? [:]
        selections = defaults.dictionary(forKey: "mcpFolderSelections") as? [String: String] ?? [:]
        guard readsStatuses, let data = try? Data(contentsOf: file),
              let archive = try? JSONDecoder().decode(MCPStatusArchive.self, from: data) else { return }
        statuses = archive.folders
        accountStatuses = archive.accounts
    }

    // MARK: Status

    /// The status shown for a Session: its folder's last status, with the Account's shared part (claude.ai
    /// connectors, plugin servers) from whichever folder answered more recently (ADR 0135).
    func status(at place: ConnectorPlace) -> MCPStatusSnapshot? {
        let folder = statuses[place.key]
        let shared = accountStatuses[place.accountKey]
        guard let folder else { return shared.map { MCPStatusSnapshot(at: $0.at, servers: $0.servers, coversFolder: false) } }
        guard let shared, shared.at > folder.at else { return folder }
        return MCPStatusSnapshot(at: shared.at, servers: folder.servers.filter { $0.origin == .config } + shared.servers)
    }

    /// Keeps a status: the folder's whole list, and its shared part for every folder of the Account. Saved.
    func record(_ status: [MCPServerStatus], at place: ConnectorPlace) {
        let choice = choice(at: place)
        let list = place.connectors.complete(status, from: choice.known, choice: choice)
        let now = Date()
        statuses[place.key] = MCPStatusSnapshot(at: now, servers: list)
        accountStatuses[place.accountKey] = MCPStatusSnapshot(at: now, servers: list.filter { $0.origin != .config })
        save()
    }

    private func save() {
        let archive = MCPStatusArchive(folders: statuses, accounts: accountStatuses)
        guard let data = try? JSONEncoder().encode(archive) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func isChecking(_ place: ConnectorPlace) -> Bool { checking[place.key] != nil }

    // MARK: Rows

    /// Every server known for the Session's folder: in the config files, as far as they're known without a process, and in the last status.
    func rows(at place: ConnectorPlace) -> [MCPRow] {
        MCPRow.rows(config: place.connectors.servers(at: place), status: status(at: place), projectFile: place.connectors.traits.projectFile)
    }

    /// The Session's connectors its agent can use (config, plugin, claude.ai), and how many more are off because they
    /// need a sign-in, failed or weren't loaded (ADR 0135).
    func visible(at place: ConnectorPlace) -> (rows: [MCPRow], hidden: Int) {
        let all = rows(at: place)
        let rows = all.filter { !$0.isUnavailable }
        return (rows, all.count - rows.count)
    }

    /// "6 connectors", "4 of 6 connectors" for the Session card's chip (ADR 0135).
    func summary(at place: ConnectorPlace) -> String {
        let rows = visible(at: place).rows
        let selection = selection(at: place)
        let on = rows.filter { selection.includes($0.name) }.count
        if rows.isEmpty { return status(at: place) == nil ? "Connectors" : "No connectors" }
        let noun = rows.count == 1 ? "connector" : "connectors"
        return on == rows.count ? "\(on) \(noun)" : "\(on) of \(rows.count) \(noun)"
    }

    /// What a server's status means, in words. Nil: it has none.
    func state(of row: MCPRow, at place: ConnectorPlace) -> String? {
        guard let status = row.status else { return nil }
        let harness = place.account.harness.name
        return switch status.state {
        case .connected: status.toolCount == 1 ? "Connected · 1 tool" : "Connected · \(status.toolCount) tools"
        case .needsAuth where !status.canSignIn: "Needs a sign-in, but its sign-in doesn't accept \(harness) (set a client ID in its config)"
        case .needsAuth: status.neverConnected ? "Not connected yet" : "Needs a sign-in"
        case .failed: status.error ?? "Failed"
        case .pending: "Connecting…"
        case .disabled where !selection(at: place).includes(row.name): "Switched off in this folder"
        case .disabled: "Disabled in \(harness)'s config"
        case .other(let raw): raw
        }
    }

    // MARK: Choices

    /// What the next start of a Session there applies: the folder's switches and the tools' permissions (ADR 0135).
    func choice(at place: ConnectorPlace) -> ConnectorChoice {
        ConnectorChoice(selection: selection(at: place), tools: policies(of: place.accountKey), known: status(at: place)?.servers ?? [])
    }

    /// The folder's switches (ADR 0135): one choice per folder and Account, shared by every Session there. All on
    /// when none was saved.
    func selection(at place: ConnectorPlace) -> MCPSelection {
        _ = version
        guard let json = selections[place.key],
              let sel = try? JSONDecoder().decode(MCPSelection.self, from: Data(json.utf8)) else { return .all }
        return sel
    }

    /// Saves the folder's switches. Idle headless processes in the folder are stopped so their next turn starts
    /// with them; busy ones and open terminals pick them up on their next start.
    func select(_ selection: MCPSelection, at place: ConnectorPlace) async {
        selections[place.key] = selection == .all ? nil : (try? JSONEncoder().encode(selection)).map { String(decoding: $0, as: UTF8.self) }
        defaults.set(selections, forKey: "mcpFolderSelections")
        version += 1
        for id in needs.sessions(place) { _ = await needs.stopIdleProcess(id) }
    }

    private func policyKey(_ account: String, _ server: String, _ tool: String) -> String { "\(account)|\(server)|\(tool)" }

    /// An Account's chosen permissions, by server and tool.
    func policies(of account: String) -> [String: [String: MCPToolPolicy]] {
        var out: [String: [String: MCPToolPolicy]] = [:]
        for (key, raw) in policies {
            let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == account, let policy = MCPToolPolicy(rawValue: raw) else { continue }
            out[parts[1], default: [:]][parts[2]] = policy
        }
        return out
    }

    func policy(_ server: String, _ tool: String, at place: ConnectorPlace) -> MCPToolPolicy {
        policies[policyKey(place.accountKey, server, tool)].flatMap(MCPToolPolicy.init) ?? .ask
    }

    /// Sets the permission of some tools of a server. An idle process of the Session restarts with it; other
    /// Sessions pick it up when they next start.
    func setPolicy(_ policy: MCPToolPolicy, server: String, tools: [String], at place: ConnectorPlace) async {
        for tool in tools { policies[policyKey(place.accountKey, server, tool)] = policy == .ask ? nil : policy.rawValue }
        defaults.set(policies, forKey: "mcpToolPolicies")
        _ = await needs.stopIdleProcess(place.session)
    }

    // MARK: Asking a process (ADR 0135)

    /// The Session's running process, else a helper already started for the folder, else (only when `start`) a new helper. Viewing never
    /// starts one (principle 1). `helper`: never the Session's own. Nil too once the app is quitting.
    private func control(_ place: ConnectorPlace, start: Bool, helper wantsHelper: Bool = false) async throws -> (any ConnectorControl)? {
        if !wantsHelper, let running = place.connectors.running(place.session) { return running }
        let key = place.key
        if let helper = helpers[key] { return helper }
        guard start, let services = await needs.services(place.account.harness), !isClosing else { return nil }
        let start = UUID()
        let starting = Task {
            guard let helper = try await place.connectors.startHelper(at: place, services: services) else { return }
            // Another click may have started one meanwhile, or the app is quitting.
            if isClosing || helpers[key] != nil { await helper.stop() } else { helpers[key] = helper }
        }
        startingHelpers[start] = starting
        defer { startingHelpers[start] = nil }
        try await starting.value
        return helpers[key]
    }

    /// Once a Session's process has started: its status, after its servers settle. One that would start servers for it is asked only
    /// while the folder's status isn't known.
    func processStarted(at place: ConnectorPlace) async {
        guard place.connectors.traits.readingIsFree || statuses[place.key] == nil,
              let list = try? await place.connectors.running(place.session)?.settledStatus() else { return }
        record(list, at: place)
    }

    /// After a turn: ask the Session's process, at most once a minute, so the next spawn knows which servers
    /// need a sign-in. Spawns nothing.
    func turnEnded(at place: ConnectorPlace) async {
        if let at = status(at: place)?.at, Date().timeIntervalSince(at) < 60 { return }
        await refreshIfRunning(place)
    }

    /// The popover opened: ask a process that runs anyway, if that starts nothing.
    func refreshIfRunning(_ place: ConnectorPlace) async {
        guard place.connectors.traits.readingIsFree, let control = try? await control(place, start: false),
              let list = try? await control.status() else { return }
        record(list, at: place)
    }

    /// Refresh: the status from the running process, or from a helper started for it and stopped after.
    func check(_ place: ConnectorPlace) async {
        let key = place.key
        guard checking[key] == nil else { return }
        checking[key, default: 0] += 1
        // What the last try said.
        if let last = needs.message(), last.hasPrefix("Couldn't refresh") || last.hasPrefix("Couldn't check the MCP") { needs.show(nil) }
        do {
            guard let running = try await control(place, start: true) else { checkEnded(key); return }
            do { record(try await running.settledStatus(), at: place) } catch where running.needsRestart(after: error) {
                guard await needs.stopIdleProcess(place.session) else {
                    needs.show("Couldn't refresh: a server this Session was started without has been removed. Refresh again once \(place.account.harness.agentName) is done and no command runs.")
                    checkEnded(key)
                    return
                }
                // The next message starts it anew. Until then a helper tells.
                if let helper = try await control(place, start: true) { record(try await helper.settledStatus(), at: place) }
            }
        } catch {
            needs.show("Couldn't check the MCP servers: \(error)")
        }
        checkEnded(key)  // or the helper would count as still in use
        await releaseHelperIfDone(key)
    }

    /// Refresh tools list: reconnects, then the status again (the running process, or a helper).
    func refresh(_ name: String, at place: ConnectorPlace) async {
        let key = place.key
        checking[key, default: 0] += 1
        do {
            guard let control = try await control(place, start: true) else { checkEnded(key); return }
            try await control.reconnect(name)
            record(try await control.settledStatus(), at: place)
        } catch {
            needs.show("Couldn't refresh \(name): \(error)")
        }
        checkEnded(key)
        await releaseHelperIfDone(key)
    }

    private func checkEnded(_ key: String) {
        guard let n = checking[key] else { return }
        checking[key] = n > 1 ? n - 1 : nil
    }

    /// Stops the folder's helper once nothing waits on it.
    private func releaseHelperIfDone(_ key: String) async {
        let waiting = signIns.contains { slot, signIn in
            guard slot.hasPrefix(key + "\n") else { return false }
            if case .failed = signIn.phase { return false }
            return true
        }
        guard !waiting, checking[key] == nil, let helper = helpers.removeValue(forKey: key) else { return }
        await helper.stop()
    }

    /// The app is quitting: stop every helper, also those still starting, and start no more.
    func stopHelpers() async {
        isClosing = true
        let running = helpers.values, starting = startingHelpers.values
        helpers = [:]
        for helper in running { await helper.stop() }
        for start in starting { _ = await start.result }  // stops its own
    }

    // MARK: Sign-in (ADR 0135)

    private func slot(_ name: String, _ place: ConnectorPlace) -> String { place.key + "\n" + name }

    func signIn(_ name: String, at place: ConnectorPlace) -> MCPSignIn? { signIns[slot(name, place)] }

    /// Connect: the page opens in the browser. A server whose sign-in comes back to the harness is followed to its end; a claude.ai
    /// connector waits for Done.
    func startSignIn(_ name: String, at place: ConnectorPlace) async {
        let key = place.key, slot = slot(name, place)
        var signIn = MCPSignIn(phase: .starting)
        signIns[slot] = signIn
        do {
            guard let control = try await control(place, start: true, helper: place.connectors.traits.signsInWithHelper)
            else { signIns[slot] = nil; return }
            let start = try await control.signIn(name)
            // Cancelled meanwhile, which may have stopped the helper.
            guard signIns[slot]?.token == signIn.token else { return await releaseHelperIfDone(key) }
            signIn.phase = .waiting(url: start.url, callbackExpected: start.callbackExpected)
            signIns[slot] = signIn
            open(start.url)
            if start.callbackExpected { await follow(name, control, at: place, token: signIn.token) }
        } catch {
            guard signIns[slot]?.token == signIn.token else { return }  // cancelled, which stops the helper
            signIns[slot] = MCPSignIn(phase: .failed(place.connectors.signInFailure(error)))
            await releaseHelperIfDone(key)
        }
    }

    private func follow(_ name: String, _ control: any ConnectorControl, at place: ConnectorPlace, token: UUID) async {
        let slot = slot(name, place)
        let end = await control.followSignIn(name, wanted: { signIns[slot]?.token == token }, report: { record($0, at: place) })
        guard signIns[slot]?.token == token else { return }  // cancelled or replaced
        switch end {
        case .signedIn:
            signIns[slot] = nil
            await serversChanged(at: place)
        case .failed(let why): signIns[slot] = MCPSignIn(phase: .failed(why))
        }
        await releaseHelperIfDone(place.key)
    }

    /// Done (claude.ai connectors): reconnect the server and read its status.
    func finishSignIn(_ name: String, at place: ConnectorPlace) async {
        let slot = slot(name, place), token = signIns[slot]?.token
        do {
            if let control = try await control(place, start: false) {
                try await control.reconnect(name)
                let list = try await control.settledStatus()
                record(list, at: place)
                guard signIns[slot]?.token == token else { return await releaseHelperIfDone(place.key) }  // cancelled or started again
                if list.first(where: { $0.name == name })?.state == .needsAuth {
                    signIns[slot] = MCPSignIn(phase: .failed("Still not signed in. Finish on claude.ai, then try again."))
                } else {
                    signIns[slot] = nil
                }
            } else {
                signIns[slot] = nil
            }
        } catch where signIns[slot]?.token == token {
            signIns[slot] = MCPSignIn(phase: .failed(place.connectors.signInFailure(error)))
        } catch {}  // cancelled, which stops the helper it waited for
        await releaseHelperIfDone(place.key)
    }

    func cancelSignIn(_ name: String, at place: ConnectorPlace) async {
        signIns[slot(name, place)] = nil
        await releaseHelperIfDone(place.key)
    }

    // MARK: The harness's config (ADR 0130)

    /// Where claude.ai connectors are disconnected: the CLI can't do it locally (`mcp_clear_auth` refuses
    /// `claudeai-proxy`, cli-facts), and its own TUI sends people there too.
    static let claudeAIConnectorsURL = URL(string: "https://claude.ai/settings/connectors")!

    /// Disconnect: a claude.ai connector opens claude.ai's connector settings; any other server forgets its
    /// sign-in through the harness. Returns its error, or nil.
    func disconnect(_ status: MCPServerStatus, at place: ConnectorPlace) async -> String? {
        if status.origin == .claudeAI {
            open(Self.claudeAIConnectorsURL)
            return nil
        }
        return await change(.logout(name: status.name), at: place)
    }

    /// Has the harness change its own config, in the place's folder and Account. Returns its error, or nil.
    func change(_ command: MCPConfigCommand, at place: ConnectorPlace) async -> String? {
        let key = place.key, listsAtOnce = place.connectors.traits.listsChangesAtOnce
        guard let services = await needs.services(place.account.harness) else { return nil }
        do {
            try await place.connectors.change(command, at: place, known: status(at: place)?.servers ?? [], services: services)
        } catch { return "\(error)" }
        if case .logout(let name) = command, var snapshot = statuses[key],
           let i = snapshot.servers.firstIndex(where: { $0.name == name }) {
            snapshot.servers[i].state = .needsAuth  // until the next check says otherwise
            statuses[key] = snapshot
        }
        if listsAtOnce { list(command, account: place.accountKey) }
        version += 1
        await serversChanged(at: place)
        return nil
    }

    /// A server of the user's own is there, or gone, in every folder of the Account.
    private func list(_ command: MCPConfigCommand, account: String) {
        for (key, var snapshot) in statuses where key.hasPrefix(account + ":") {
            switch command {
            case .add(let name, _, let scope):
                snapshot.servers.append(MCPServerStatus(name: name, state: .other("Not checked yet"), origin: .config, scope: scope.rawValue))
            case .remove(let name, _): snapshot.servers.removeAll { $0.name == name && $0.origin == .config }
            case .logout: break
            }
            statuses[key] = snapshot
        }
        save()
    }

    /// The Account's running Sessions learn that a server or a sign-in changed. Ones that can't take it as they run restart if they're idle.
    private func serversChanged(at place: ConnectorPlace) async {
        for id in await place.connectors.serversChanged(for: place.account) { _ = await needs.stopIdleProcess(id) }
    }
}
