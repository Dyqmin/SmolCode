import AppCore
import CommandSystem
import Foundation
import Observation
import Runners
import SessionIndex

/// The harnesses and which one runs each Session (ADRs 0213, 0222, 0223). The one place that goes from a harness to its driver: a new
/// harness is registered here.
@MainActor @Observable
final class HarnessRegistry {
    @ObservationIgnored let claude: ClaudeDriver
    @ObservationIgnored let codex: CodexDriver
    @ObservationIgnored private unowned var context: (any HarnessContext)!
    @ObservationIgnored private let defaults: UserDefaults

    /// Of each Session made here since launch: a draft's can still change, so views follow it.
    private var new: [SessionID: Harness] = [:]
    /// Indexed Sessions', read once: views ask on every render.
    @ObservationIgnored private var stored: [SessionID: Harness] = [:]

    /// `paths`: the Default Accounts' folders. `threads`: the Sessions started here by their harness's ID for them.
    init(defaults: UserDefaults, paths: AppPaths, accounts: [AccountRecord], threads: [String: SessionID]) {
        self.defaults = defaults
        claude = ClaudeDriver(defaults: defaults, projects: paths.claudeProjects)
        codex = CodexDriver(defaults: defaults, home: paths.codexHome, threads: threads)
        setAccounts(accounts)
    }

    func attach(to context: any HarnessContext) {
        self.context = context
        claude.context = context
        codex.context = context
    }

    // MARK: Drivers

    func driver(_ harness: Harness) -> any HarnessDriver {
        switch harness {
        case .claudeCode: claude
        case .codex: codex
        }
    }

    func driver(of id: SessionID) -> any HarnessDriver { driver(harness(of: id)) }

    /// Those set up on this Mac, in the picker's order.
    var available: [Harness] { Harness.allCases.filter { driver($0).isAvailable } }

    // MARK: Whose Session it is

    /// A new Session's as it was picked or inherited here, else the index's. It never changes once the Session has started.
    func harness(of id: SessionID) -> Harness {
        if let new = new[id] { return new }
        if let stored = stored[id] { return stored }
        // Neither made here nor indexed: nothing can run it, and the answer isn't remembered.
        guard let record = context.record(of: id) else { return .claudeCode }
        stored[id] = record.harness
        return record.harness
    }

    /// Every Session made here gets its harness when it's made.
    func set(_ harness: Harness, of id: SessionID) { new[id] = harness }

    /// A new Session's agent, with what was picked last for it.
    func begin(_ id: SessionID, with harness: Harness) {
        set(harness, of: id)
        driver(harness).begin(id)
    }

    /// The one picked last, for the next new Session (ADR 0156), while it's still set up on this Mac.
    var lastPicked: Harness {
        get {
            let picked = defaults.string(forKey: "newSessionHarness").flatMap(Harness.init) ?? .claudeCode
            return driver(picked).isAvailable ? picked : .claudeCode
        }
        set { defaults.set(newValue.rawValue, forKey: "newSessionHarness") }
    }

    // MARK: Accounts

    /// True: some folders are read now that weren't, or the other way round.
    @discardableResult
    func setAccounts(_ accounts: [AccountRecord]) -> Bool {
        let changed = Harness.allCases.map { harness in driver(harness).setAccounts(accounts.filter { $0.harness == harness }) }
        return changed.contains(true)
    }

    /// Those a Workspace picks an Account of: set up here, or picked before.
    func withAccounts(_ picked: [Harness: Int64]) -> [Harness] { Harness.allCases.filter { driver($0).isAvailable || picked[$0] != nil } }

    /// Every Account's folders, for the index.
    var indexedFolders: (projects: [URL], codexHomes: [URL]) { (claude.projects, codex.homes) }

    /// Where a harness lists its running processes, for the session lock and the working state.
    var liveSessionFolders: [URL] { claude.liveSessionFolders }

    // MARK: Files

    /// The Session whose transcript this file is; nil: not a transcript.
    func sessionID(ofFile url: URL) -> SessionID? {
        Harness.allCases.map(driver).first { $0.owns(url) }?.sessionID(ofFile: url)
    }

    /// The Workspace's repos and Accounts, for every harness's commands.
    func readCommands(repos: [URL], account: (Harness) -> AccountRecord) {
        for harness in Harness.allCases { driver(harness).readCommands(repos: repos, account: account(harness)) }
    }

    /// The Session a write to this file means work in; nil: none, or its harness says itself which Sessions work.
    func sessionID(workingIn url: URL) -> SessionID? {
        Harness.allCases.map(driver).first { $0.owns(url) }.flatMap { $0.writesMeanWork ? $0.sessionID(ofFile: url) : nil }
    }

    /// Calls `changed` with the transcripts that changed, whichever harness wrote them, and `working` with a harness's working
    /// Sessions. Spawns nothing.
    func startWatching(_ changed: @escaping ProjectsWatcher.Handler, working: @escaping @MainActor (Harness, Set<SessionID>) -> Void) {
        for harness in Harness.allCases { driver(harness).startWatching(changed) { working(harness, $0) } }
    }
}

/// Short forms for views and shared code.
extension AppModel {
    func harness(of id: SessionID) -> Harness { harnesses.harness(of: id) }
    func driver(of id: SessionID) -> any HarnessDriver { harnesses.driver(of: id) }

    /// Whether the Session's harness has `feature`. False without a Session.
    func has(_ feature: HarnessFeatures, _ id: SessionID?) -> Bool {
        id.map { driver(of: $0).features.contains(feature) } ?? false
    }

    func hasTerminal(_ id: SessionID?) -> Bool { id.map { driver(of: $0).terminal != nil } ?? false }
    func hasContextReport(_ id: SessionID?) -> Bool { id.map { driver(of: $0).contextReport != nil } ?? false }

    /// The folder whose Connectors a Session has. Nil when it has none, or its harness's aren't set up here.
    func connectorFolder(of id: SessionID) -> URL? {
        driver(of: id).connectors == nil ? nil : drafts.newSessions[id] ?? drafts[id]?.folder ?? runtimes[id]?.cwd ?? (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
    }

    /// Whose Connectors a Session has now. Work that waits takes it when it starts.
    func connectorPlace(of id: SessionID) -> ConnectorPlace? {
        guard let connectors = driver(of: id).connectors, let folder = connectorFolder(of: id) else { return nil }
        return ConnectorPlace(session: id, folder: folder, account: account(of: id), connectors: connectors)
    }

    /// The Sessions of this app running in a folder and Account, the place's own included.
    func connectorSessions(at place: ConnectorPlace) -> [SessionID] {
        let key = place.key
        return Set(runtimes.keys).union(terminals.keys).union([place.session]).filter { connectorPlace(of: $0)?.key == key }
    }

    /// Whether a change of the Connectors waits for a start: some Session in the folder has a process running (a turn, an open terminal).
    func connectorChangeIsPending(at place: ConnectorPlace) -> Bool {
        connectorSessions(at: place).contains { runtimes[$0]?.runner.isProcessRunning == true || terminals[$0]?.isProcessRunning == true }
    }

    /// Has the Session's harness change its own config. Returns its error, or nil. Where changes are listed at once, an added server is asked
    /// about right away.
    func changeConnectors(_ command: MCPConfigCommand, for id: SessionID) async -> String? {
        guard let place = connectorPlace(of: id) else { return "\(agentName(id)) isn't available." }
        if let problem = await connectors.change(command, at: place) { return problem }
        if place.connectors.traits.listsChangesAtOnce, case .add = command { Task { await self.connectors.check(place) } }
        return nil
    }

    /// What `/` offers in the Session.
    func commands(of id: SessionID?) -> CommandRegistry? { id.map { driver(of: $0).commands(of: $0) } }

    /// "Claude" or "Codex", for texts about the Session's agent.
    func agentName(_ id: SessionID?) -> String { (id.map(harness(of:)) ?? .claudeCode).agentName }

    /// The agent a new Session runs with, until its first prompt. Remembered for the next one.
    func setDraftHarness(_ harness: Harness, for id: SessionID) {
        guard drafts[id] != nil, harness != self.harness(of: id) else { return }
        harnesses.begin(id, with: harness)
        sessionAccounts[id] = workspaceAccount(harness).id
        harnesses.lastPicked = harness
    }
}
