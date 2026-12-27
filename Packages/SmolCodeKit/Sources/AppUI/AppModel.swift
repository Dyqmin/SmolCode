import AppCore
import AppKit
import CommandSystem
import Darwin
import Foundation
@preconcurrency import UserNotifications
import Git
import GRDB
import Layouts
import Processes
import ReadModel
import Runners
import SessionIndex

/// Where the app's own data lives. Nothing here is under `~/.claude`.
public struct AppPaths: Sendable {
    public var claudeProjects: URL
    public var support: URL
    /// Codex's folder (`$CODEX_HOME`, `~/.codex`), read for its Sessions and never written. Nil: no Codex (tests, fixtures).
    public var codexHome: URL? = nil

    public init(claudeProjects: URL, support: URL, codexHome: URL? = nil) {
        self.claudeProjects = claudeProjects
        self.support = support
        self.codexHome = codexHome
    }

    public var indexDatabase: URL { support.appending(path: "index.sqlite") }
    public var layouts: URL { support.appending(path: "Layouts") }
    /// The user's theme presets (ADR 0089).
    public var themes: URL { support.appending(path: "Themes") }
    /// Working folders of No-folder Sessions, one per Session (ADR 0047).
    public var scratch: URL { support.appending(path: "Scratch") }
    /// Downloaded speech models (ADR 0062).
    public var models: URL { support.appending(path: "Models") }
    /// Where new Sessions' worktrees were made before ADR 0204; still listed, nothing new goes there.
    public var worktrees: URL { support.appending(path: "Worktrees") }
    /// The CLI's own config file (`~/.claude.json`), read for MCP server definitions. Never written.
    public var claudeJSON: URL {
        claudeProjects.deletingLastPathComponent().deletingLastPathComponent().appending(path: ".claude.json")
    }
    /// Always in the standard support folder, even for test paths: the audit is machine-wide (by Marker),
    /// so every copy of the app, tests included, competes for the same lock.
    public var instanceLock: URL { AppPaths.standardSupport.appending(path: "instance.lock") }

    static var standardSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName)
    }

    public static var standard: AppPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let codex = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return AppPaths(claudeProjects: home.appending(path: ".claude/projects"), support: standardSupport,
                        codexHome: codex ?? home.appending(path: ".codex"))
    }

    /// The standard paths, unless launched with `-claudeProjectsPath DIR` and `-supportPath DIR` (design work
    /// and screenshots on synthetic Sessions from `scripts/make-fixtures --showcase`).
    public static var launch: AppPaths {
        var paths = standard
        let d = UserDefaults.standard
        if let p = d.string(forKey: "claudeProjectsPath") {
            paths.claudeProjects = URL(fileURLWithPath: p)
            paths.codexHome = nil  // synthetic Sessions only; `-codexHomePath DIR` adds Codex's
        }
        if let p = d.string(forKey: "codexHomePath") { paths.codexHome = URL(fileURLWithPath: p) }
        if let p = d.string(forKey: "supportPath") { paths.support = URL(fileURLWithPath: p) }
        return paths
    }
}

/// Top-level state for one window. State flows down from the index (ADR 0005); views send intents up.
/// Launching and browsing spawn no process (principle 1).
@MainActor @Observable
public final class AppModel {
    public let paths: AppPaths
    public let store: SessionIndexStore
    @ObservationIgnored public let indexer: SessionIndexer
    public let layouts: LayoutStore
    public let toggles: ToggleState
    public let motion = MotionSettings()
    let activity = ActivityMonitor()
    let commands: CommandsModel
    /// The Sessions' pull requests and GitHub's word on them (ADR 0177).
    let pullRequests: PullRequestsModel
    /// Sessions Claude started from others (ADR 0205).
    let nested: NestedSessionsModel

    public private(set) var sidebar = SidebarSnapshot()
    /// Session search, when open, and which Sessions it starts with (ADR 0046).
    var sessionSearch: SessionSearchScope?
    /// The Find in Files dialog, over a folder (ADR 0118).
    var findInFilesRequest: FindInFilesRequest?
    /// Fork families the user collapsed in the sidebar (expanded is the default, ADR 0039).
    public private(set) var forksCollapsed: Set<SessionID> = []
    /// `!` commands per Session, until they go with a prompt (ADR 0068). Kept in memory only.
    var shellCommands: [SessionID: [ShellCommand]] = [:]
    /// Diff comments per Session, until they go with a prompt (ADR 0071). Kept in memory only.
    /// Comments on a proposed plan, per Session, until it's answered (ADR 0072).
    var planReviews: [SessionID: PlanReview] = [:]
    /// Whether the side pane shows its Files tab (ADRs 0112, 0194), and the files' data while the tab exists.
    var filesPanelOpen: Bool { toggles.sidePane.isShown(.filesPanel) }
    let files = FilesModel()

    func toggleFilesPanel() { toggles.sidePane.toggle(.filesPanel) }
    func showFilesPanel() { toggles.sidePane.show(.filesPanel) }

    /// The same for its Changes tab (ADR 0196).
    var changesPanelOpen: Bool { toggles.sidePane.isShown(.changes) }
    let changedFiles = FilesModel(kind: .changes)

    func toggleChangesPanel() { toggles.sidePane.toggle(.changes) }

    /// The side pane's plain shells, by Session (ADR 0197).
    var shellTerminals: [SessionID: ShellTerminals] = [:]
    /// Its × was clicked while a program runs in it: asks first.
    var terminalToClose: ShellTerminal?
    /// The pane's last tab was closed and was this terminal: it stays in the bar while the pane slides out.
    @ObservationIgnored var closingShellTerminal: (session: SessionID, terminal: SessionID)?

    /// Side chats (ADR 0074): whether the side pane shows their tab, the selected Session's side chats from the index, where
    /// each branched in its transcript, the open one per Session, and the ones made here that the index hasn't
    /// listed yet.
    var sideChatPanelOpen: Bool { toggles.sidePane.isShown(.sideChat) }
    var sideChatsOfFamily: [SideChatSummary] = []
    var sideChatBranchOffsets: [String: ByteOffset] = [:]
    var sideChatTabs: [SessionID: SideChatTabs] = [:]
    /// Questions being written, so each side chat's field keeps its own.
    var sideChatDrafts: [SideChatDraft: String] = [:]
    /// The Session whose last side chat tab was closed: the tab stays while the pane slides out, then goes.
    @ObservationIgnored var closingSideChats: SessionID?
    var startingSideChats: [SessionID: StartingSideChat] = [:]
    /// Which Session each side chat run here belongs to (its "needs you" counts for that Session).
    var sideChatParents: [SessionID: SessionID] = [:]
    var sideTranscript: TranscriptModel?
    @ObservationIgnored var sideChatObservation: AnyDatabaseCancellable?
    @ObservationIgnored var sideChatRoot: String?
    @ObservationIgnored var sideRecordObservation: AnyDatabaseCancellable?
    /// Where the next `!` command runs, when a `cd` moved it inside the Session's folder (ADR 0070).
    var shellCwd: [SessionID: String] = [:]
    /// `!` commands typed, newest last, for ↑ in shell mode (ADR 0070). In the app's defaults.
    var shellHistory: [String] = []

    public func setForksExpanded(_ original: SessionID, _ expanded: Bool) {
        if expanded { forksCollapsed.remove(original) } else { forksCollapsed.insert(original) }
    }
    /// Sidebar Sections the user collapsed (expanded is the default). In the app's defaults.
    public private(set) var sectionsCollapsed: Set<Int64> = []

    /// Dragging a Section to another place in the sidebar (ADR 0209).
    @ObservationIgnored lazy var sectionReorder = SectionReorder(motion: motion)

    /// Where the pointer was, and when, at the last click that showed or hid sidebar rows (`sidebarRowsJustToggled`).
    @ObservationIgnored var sidebarToggle: (pointer: NSPoint, at: Date)?

    public func setSectionExpanded(_ section: Int64, _ expanded: Bool) {
        if expanded { sectionsCollapsed.remove(section) } else { sectionsCollapsed.insert(section) }
        defaults.set(Array(sectionsCollapsed), forKey: "sectionsCollapsed")
    }
    public private(set) var selectedSession: SessionRecord?
    public private(set) var selectedSessionID: SessionID?
    /// The open transcript (nil when nothing is selected).
    var transcript: TranscriptModel? {
        didSet {
            // In-flight rows reconcile whenever the outline changes, on screen or not (the Changes view may be
            // showing when the reply lands; reconciling only from the transcript view left stale rows behind).
            guard let t = transcript else { return }
            let id = t.sessionID
            t.isStopped = { [weak self] in self?.wasStopped(command: $0, in: id) == true }
            t.onRowsChanged = { [weak self, weak t] rows in self?.runtimes[id]?.reconcile(with: rows, lines: t?.recentMessageLines ?? [:]) }
        }
    }
    public private(set) var indexing = false
    public private(set) var lastIndexError: String?

    /// Headless Runners by Session (only Sessions with a process, or one about to start).
    var runtimes: [SessionID: SessionRuntime] = [:]
    /// New Sessions chosen in the UI that have no JSONL yet: their cwd.
    var newSessions: [SessionID: URL] = [:]
    /// New Sessions before their first prompt: folder and Section can still change (ADR 0047).
    var drafts: [SessionID: NewSessionDraft] = [:]
    /// New Sessions that start as a fork (ADR 0039): the parent and, for "Fork from Here", the message to cut
    /// after. The fork is created by the first prompt, like any new Session.
    var pendingForks: [SessionID: PendingFork] = [:]
    /// Forks not filed yet: they join the parent's Section once, at the first prompt (ADR 0049).
    private var forksToFile: Set<SessionID> = []
    var processStatus: String?

    /// Closes the error banner (its ×).
    func dismissProcessStatus() { processStatus = nil }
    /// A Session started, or took a message: why one couldn't before is history.
    func forgetFailedStart() {
        if processStatus?.hasPrefix("Couldn't start") == true || processStatus?.hasPrefix("Couldn't run") == true { processStatus = nil }
    }
    /// Bumped when a context window is learned, so the context meter re-reads the table.
    var contextWindowsVersion = 0
    /// Each login's latest limits, kept across launches.
    private(set) var planLimits: [AccountKey: PlanLimits] = [:]
    @ObservationIgnored private var savedPlanLimits: [AccountKey: PlanLimits] = [:]
    /// The Account each Session not yet in the index runs under (drafts, new Sessions, forks; ADR 0109).
    var sessionAccounts: [SessionID: Int64] = [:]
    /// Login and provider variables in the app's environment, read once at launch (it can't change while the
    /// app runs). They reach every child and override every Account's stored login (ADR 0109).
    @ObservationIgnored let launchEnvironment = ProcessInfo.processInfo.environment
    /// The banner about them was closed.
    var environmentCredentialsDismissed = false
    /// Opens a login page; tests take it instead.
    @ObservationIgnored var openLoginPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Accounts whose Log In… opened Terminal and haven't been seen logged in since: re-checked when the app
    /// becomes active again (the app can't see the login finish).
    var pendingLogins: Set<Int64> = []
    /// The login that goes on in the browser; one at a time, as the harness's own page needs a port.
    var browserLogin: BrowserLogin?
    struct BrowserLogin {
        var account: AccountRecord
        var cancel: @MainActor () async -> Void
    }
    /// Sessions whose process still has an old login, as it was at work: it starts again before the next message.
    @ObservationIgnored var outdatedProcesses: Set<SessionID> = []
    @ObservationIgnored var activationObserver: NSObjectProtocol?
    @ObservationIgnored var resignObserver: NSObjectProtocol?
    /// The Account a turn just found logged out, for the Log In banner (ADR 0109).
    var notLoggedInAccount: AccountRecord?
    /// Each Account's login as its harness last told it, while the app runs (ADR 0109).
    var accountStatus: [Int64: AccountStatusCheck] = [:]
    /// What's typed in the composer (ADR 0200).
    let composerDraft = ComposerDraft()
    /// Text a visual's `sendPrompt()` puts into the composer (consumed by `ComposerView`).
    var composerPrefill: String?
    /// Dictated text to add to the composer's text (consumed by `ComposerView`).
    var composerInsert: String?
    /// Text quoted from replies, waiting in the composer to go with the next message, per Session (ADR 0110).
    var composerQuotes: [SessionID: [String]] = [:]
    /// Comments on lines of files in the Files panel, waiting in the composer to go with the next message, per
    /// Session (ADR 0114).
    var composerComments: [SessionID: [CodeComment]] = [:]
    /// Code attached as context from the Files panel, waiting in the composer, per Session (ADR 0117).
    var composerExcerpts: [SessionID: [CodeExcerpt]] = [:]
    /// Images pasted, dropped or picked, waiting in the composer, per Session (ADR 0170).
    var composerImages: [SessionID: [ShownImage]] = [:]
    /// Text quoted for a side chat question, waiting in the side chat field, per Session (ADR 0110).
    var sideChatQuotes: [SessionID: String] = [:]
    /// Bumped to give the composer the keyboard (Quote).
    var composerFocusRequest = 0
    /// Bumped to give the side chat field the keyboard (Ask in Side Chat).
    var sideChatFocusRequest = 0
    /// The composer's mic (ADR 0062), made on first use.
    @ObservationIgnored private var _dictation: DictationModel?
    var dictation: DictationModel {
        if let d = _dictation { return d }
        let d = DictationModel(modelsFolder: paths.models)
        d.onText = { [weak self] in self?.composerInsert = $0 }
        d.onError = { [weak self] in self?.processStatus = $0 }
        _dictation = d
        return d
    }
    /// A `/usage` check is running (the status strip's limit rows show "…").
    var refreshingPlanLimits = false
    /// The selected Session's changed files: read when it's selected, after each turn, and while the Changes tab
    /// shows them (ADR 0145).
    var changes: [FileChange]? {
        didSet { changesVersion += 1 }
    }
    /// Bumped when `changes` is set (cheaper to watch than the edits themselves).
    private(set) var changesVersion = 0
    /// Bumped when a Session's MCP choice changes (the toolbar menu re-reads it).
    var mcpVersion = 0
    /// The last `mcp_status` seen per folder and Account (`mcpKey`), with when (ADR 0129). Never the config.
    var mcpStatuses: [String: MCPStatusSnapshot] = [:]
    /// Folders whose status is being checked.
    var mcpChecking: Set<String> = []
    /// Sign-ins in progress or failed, by `mcpKey` + server name.
    var mcpSignIns: [String: MCPSignIn] = [:]
    /// Helper processes started by a click (Check, Sign in) for folders with no running Session process.
    @ObservationIgnored var mcpHelpers: [String: any ConnectorControl] = [:]
    /// Per-tool MCP permissions (ADR 0132), `"<connectorAccount>|<server>|<tool>"` → `MCPToolPolicy` raw value. App-owned
    /// (defaults key `mcpToolPolicies`); applied at each start, never written to a harness's config.
    var mcpToolPolicyStore: [String: String] = [:]
    /// The Account-wide part of the last MCP status (claude.ai connectors, plugin servers), by Account (ADR 0133).
    var mcpAccountStatuses: [String: MCPStatusSnapshot] = [:]
    /// Each folder's Connector switches (ADR 0135): `mcpKey` → `MCPSelection` JSON; absent means all on.
    var mcpFolderSelections: [String: String] = [:]
    /// The MCP servers editor's Session (`/mcp`, the popover's Edit…; ADR 0130).
    var mcpEditor: MCPEditorRequest?
    /// The model Picker (`/model` with no argument).
    var showModelPicker = false
    /// The Worktrees sheet (Session ▸ Worktrees…, ADR 0061).
    var showWorktrees = false
    /// Sessions with Remote Control on (ADR 0064): kept across process restarts until turned off.
    var remoteWanted: Set<SessionID> = []
    /// Their claude.ai links, from the `remote_control` reply.
    var remoteLinks: [SessionID: URL] = [:]
    /// A native view for a built-in (`/context`, `/usage`), shown as a sheet.
    var nativeReport: NativeReport?
    /// Set while `/usage` waits for the CLI's synthetic reply.
    @ObservationIgnored var awaitingUsage = false
    /// Another copy of the app holds the instance lock. This copy never reaps or audits.
    public private(set) var otherInstanceRunning = false
    @ObservationIgnored private var instanceLock: InstanceLock?
    /// True when this copy may reap and audit (it holds the instance lock).
    var ownsProcesses: Bool { instanceLock != nil }
    /// The started model, for the app delegate's quit handling. One window, one model.
    static weak var current: AppModel?
    /// The debug inspector (⌥⌘I).
    var showDebug: Bool {
        get { toggles.panel(.debugPanel).open }
        set { toggles.panel(.debugPanel).open = newValue }
    }
    /// The Workspace switcher popover (⇧⌘O).
    var showWorkspaceSwitcher = false

    /// Closes the Workspace menu if it's open. True if it closed it (Esc layering: the composer's Esc must not stop
    /// a turn while a popover is in front).
    func closeChromePopover() -> Bool {
        guard showWorkspaceSwitcher else { return false }
        showWorkspaceSwitcher = false
        return true
    }

    /// The goals (ADR 0226), and whether the selected Session's is open under the field.
    @ObservationIgnored private(set) lazy var goals = GoalsModel(defaults: defaults)
    var showGoal = false
    /// The Workspace editor sheet (create or edit), opened from the switcher or the sidebar.
    var workspaceEditor: WorkspaceEditor.Mode?
    /// The Manage Workspaces sheet (ADR 0208).
    var showWorkspaceManager = false
    /// The Session whose Rename dialog is open, and the name in its field.
    var renamingSession: SessionID?
    var renameText = ""
    /// Idle `claude` processes of the Workspace just left, offered for stopping (M2 step 30). Nothing stops
    /// without the user's yes.
    var leftBehind: LeftBehind?
    /// Process services, created on first use: launching and browsing spawn nothing (principle 1).
    @ObservationIgnored private var _services: RunnerServices?
    var _servicesIfCreated: RunnerServices? { _services }
    /// `services` once the shell's `PATH` is read (ADR 0171): use it, not `services`, before spawning.
    func readyServices() async -> RunnerServices { await services.ready() }

    var services: RunnerServices {
        if let s = _services { return s }
        let s = RunnerServices(support: paths.support)
        s.locks.registry.directories = harnesses.liveSessionFolders
        _services = s
        return s
    }

    /// When each Workspace was last switched to (Picker ranking).
    @ObservationIgnored private(set) var workspaceRecency: [String: Date] = [:]
    @ObservationIgnored private var sidebarObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var selectionObservation: AnyDatabaseCancellable?
    /// Where the app's own settings live: `.standard` in the app, a fresh store in tests, so picks saved by one
    /// run or test never leak into another.
    @ObservationIgnored let defaults: UserDefaults
    /// The harnesses, one driver each (ADRs 0222, 0223). Shared code goes through `driver(of:)`.
    @ObservationIgnored let harnesses: HarnessRegistry
    static let unsortedLimit = 300

    public init(paths: AppPaths = .standard, inMemoryIndex: Bool = false, defaults: UserDefaults = .standard) throws {
        self.paths = paths
        self.defaults = defaults
        // Files was a panel of its own until ADR 0194: the side pane starts as it was left.
        for (old, new) in [("filesPanelOpen", "sidePaneOpen"), ("filesPanelWidth", "sidePaneWidth")]
        where defaults.object(forKey: new) == nil {
            if let value = defaults.object(forKey: old) { defaults.set(value, forKey: new) }
        }
        toggles = ToggleState(defaults: defaults, remembering: [.sidePane])
        toggles.asidesHidden = [environmentCardAside]  // off until asked for (ADR 0199)
        commands = CommandsModel(defaults: defaults)
        store = inMemoryIndex ? try SessionIndexStore() : try SessionIndexStore(path: paths.indexDatabase.path)
        let accounts = (try? store.accounts()) ?? []
        harnesses = HarnessRegistry(defaults: defaults, paths: paths, accounts: accounts,
                                    threads: (try? store.threadSessions()) ?? [:])
        indexer = SessionIndexer(store: store, projectsRoots: harnesses.indexedFolders.projects, codexHomes: harnesses.indexedFolders.codexHomes)
        pullRequests = PullRequestsModel(store: store)
        nested = NestedSessionsModel(store: store)
        layouts = LayoutStore(folder: paths.layouts)
        if let saved = defaults.dictionary(forKey: "workspaceRecency") as? [String: Date] { workspaceRecency = saved }
        shellHistory = defaults.stringArray(forKey: "shellHistory") ?? []
        sectionsCollapsed = Set((defaults.array(forKey: "sectionsCollapsed") as? [Int64]) ?? [])
        mcpToolPolicyStore = defaults.dictionary(forKey: "mcpToolPolicies") as? [String: String] ?? [:]
        mcpFolderSelections = defaults.dictionary(forKey: "mcpFolderSelections") as? [String: String] ?? [:]
        planLimits = Self.storedPlanLimits(in: defaults)
        savedPlanLimits = planLimits
        harnesses.attach(to: self)
        if !inMemoryIndex { loadMCPStatuses() }
    }

    public var currentWorkspaceID: Int64? { sidebar.workspaceId }
    public var currentWorkspace: WorkspaceRecord? { sidebar.workspaces.first { $0.id == sidebar.workspaceId } }

    /// Starts observing the index, the file watcher and background indexing. Spawns no process.
    public func start() {
        AppModel.current = self
        let saved = defaults.object(forKey: "selectedWorkspaceId") as? Int64
        observeSidebar(workspaceId: saved)
        layouts.startWatching()
        let indexer = indexer
        let store = store
        activity.ownProcesses = { [weak self] in
            guard let self else { return [] }
            // A Runner touches `lastActivity` when its process exits.
            let recent = ContinuousClock.now - .seconds(ActivityMonitor.ownExitGrace)
            return Set(runtimes.filter { $0.value.runner.isProcessRunning || $0.value.runner.lastActivity > recent }.map(\.key)
                + terminals.filter { $0.value.isProcessRunning || $0.value.lastActivity > recent }.map(\.key))
        }
        activity.sessionID = { [weak self] in self?.harnesses.sessionID(workingIn: $0) }
        activity.setRegistryFolders(harnesses.liveSessionFolders)
        activity.start()
        startAttentionSignals()
        pullRequests.shellPATH = { [weak self] in self?._servicesIfCreated?.environment.values["PATH"] }
        pullRequests.start()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recheckPendingLogins()
                self?.updateAttentionSignals()
                self?.pullRequests.appBecameActive()
            }
        }
        // Whether the app is active isn't observable.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAttentionSignals() }
        }
        watchTranscripts()
        Task { await indexInBackground() }
        // Orphans from a crash are killed (start time checked) and leaks audited. Reaping spawns nothing.
        // Only the copy holding the instance lock may reap: the audit would kill another copy's processes.
        do {
            // A perf or screenshot copy (`-viewOnlyCopy YES`, scripts/dev/perf) runs beside the user's own: it takes no
            // lock, so it never reaps or audits processes, and shows its window anyway.
            if !defaults.bool(forKey: "viewOnlyCopy") {
                instanceLock = try InstanceLock.acquire(file: paths.instanceLock)
                otherInstanceRunning = instanceLock == nil
            }
        } catch {
            processStatus = "Couldn't check for another running copy (\(error)); skipped the reap and audit."
        }
        if otherInstanceRunning {
            processStatus = "Another copy of \(AppIdentity.name) is running; skipped the reap and audit."
        } else if ownsProcesses {
            Task { processStatus = await services.reapAndAudit() }
        }
        // Debugging: `-newSessionIn FOLDER` starts a draft, with Codex if `-newSessionHarness codex`.
        if let path = defaults.string(forKey: "newSessionIn") { startNewSession(folder: URL(fileURLWithPath: path)) }
        // Debugging and memory tests: `-openSession <id>` opens a Session at launch.
        if let id = defaults.string(forKey: "openSession") { select(SessionID(id)) }
        ResizeBench.startIfAsked()
        PanelBench.startIfAsked(self)
        SwitchBench.startIfAsked()
    }

    // MARK: Observation

    /// The first snapshot is read at once (`.immediate`, ADR 0167), so the window's first frame and a Workspace switch show
    /// the right sidebar: read asynchronously, it came a frame later, after the no-Workspace hint, and the sidebar was
    /// built twice. Later changes arrive asynchronously.
    private func observeSidebar(workspaceId: Int64?) {
        let observation = ValueObservation.tracking { db in try SessionIndexStore.sidebar(db, workspaceId: workspaceId) }
            .removeDuplicates()
        sidebarObservation = observation.start(in: store.db, scheduling: .immediate) { [weak self] error in
            self?.lastIndexError = String(describing: error)
        } onChange: { [weak self] snapshot in
            guard let self else { return }
            sidebar = snapshot
            storedCwd = [:]
            storedAccounts = [:]
            accountsChanged(snapshot.accounts)
            let repos = snapshot.sections.compactMap(\.record.repoPath).map { URL(fileURLWithPath: $0) }
            harnesses.readCommands(repos: repos) { self.workspaceAccount($0) }
        }
    }

    private func observeSelection() {
        guard let id = selectedSessionID else {
            selectionObservation = nil
            selectedSession = nil
            return
        }
        let observation = ValueObservation.tracking { db in try SessionRecord.fetchOne(db, key: id.rawValue) }.removeDuplicates()
        selectionObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] record in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Views show nothing an append moves on its own; the transcript gets the size.
                if record?.ignoringAppends != self.selectedSession?.ignoringAppends { self.selectedSession = record }
                self.observeSideChats(root: record?.rootUuid)
                if let record, record.id == self.selectedSessionID?.rawValue, self.has(.movesTranscripts, record.sessionID) {
                    let driver = self.driver(of: record.sessionID)
                    driver.note(record)
                    if let file = driver.transcriptFile(of: record.sessionID, record: record) {
                        Task { await self.showMovedTranscript(file, of: record.sessionID) }
                    }
                }
                if let record, let transcript = self.transcript, transcript.sessionID.rawValue == record.id {
                    if transcript.preview != nil {
                        self.replaceForkPreview(transcript, path: record.path)
                    } else {
                        Task { await transcript.refresh(size: record.size) }
                    }
                }
            }
        }
    }

    // MARK: Indexing

    /// Cold or warm scan, then the idle metadata pass, off the main actor.
    func indexInBackground() async {
        indexing = true
        defer { indexing = false }
        do {
            _ = try await indexer.scan()
            _ = try await indexer.consumeDirty()
        } catch {
            lastIndexError = String(describing: error)
        }
        // Indexing churns through many short-lived buffers. Hand the freed pages back so the steady-state
        // footprint reflects what's on screen, not the launch work (principles.md, memory budget).
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: Intents

    public func select(_ id: SessionID?) {
        guard id != selectedSessionID else { return }
        let left = selectedSessionID
        selectedSessionID = id
        let record = id.flatMap { try? store.session($0) }
        if let id, let record { driver(of: id).note(record) }
        shellTerminalSelectionChanged(from: left)
        // A fork from a message needs headless (`--resume-session-at` is `-p` only), so it opens in the composer.
        toggles.select(id.map { (terminalByDefault && pendingForks[$0]?.point.lastLine == nil && has(.terminal, $0)) || terminals[$0]?.isProcessRunning == true ? 1 : 0 } ?? 0,
                       in: "mainSurface")
        if let id { markReviewed(id) }
        transcript?.stopWatching()
        transcript = nil
        changes = nil
        observeSelection()
        sideChatSelectionChanged()
        guard let id else { return }
        guard let record else {
            if let fork = pendingForks[id], let parentURL = transcriptURL(of: fork.from) {
                // A fork before its first prompt shows the conversation it starts with: its parent's (ADR 0176).
                let t = TranscriptModel(sessionID: id, fileURL: parentURL, preview: .init(parent: fork.from, through: fork.point.lastLine))
                t.forkParentTitle = title(of: fork.from)
                transcript = t
                Task { await t.refresh() }
            } else if newSessions[id] != nil || drafts[id] != nil {  // a new Session: its JSONL appears with the first prompt
                let file = driver(of: id).transcriptFile(of: id, record: nil)
                transcript = TranscriptModel(sessionID: id, fileURL: file ?? draftTranscriptURL(id))
                if file != nil, let transcript { Task { await transcript.refresh() } }  // not in the index yet
            } else {
                selectedSessionID = nil  // unknown ID (not indexed, not new): nothing to show
                observeSelection()
            }
            return
        }
        let url = driver(of: id).transcriptFile(of: id, record: record) ?? record.url
        let t = TranscriptModel(sessionID: id, fileURL: url)
        if record.rootUuid != nil, !record.isSideChat, let origin = try? store.forkOrigin(of: id) {
            t.forkOrigin = origin
            t.forkParentTitle = title(of: origin.parent)
        }
        transcript = t
        if let rewind = pendingRewinds[id] { t.hide(rewind.hidden) }
        Task { await t.refresh() }
        t.startWatching()
        Task { _ = try? await indexer.consume(id) }
    }

    /// A Session's transcript file: the index's path, else where a new Session's will be.
    func transcriptURL(of id: SessionID) -> URL? {
        driver(of: id).transcriptFile(of: id, record: (try? store.session(id)) ?? nil) ?? newSessions[id].map { transcriptURL(cwd: $0, id: id) }
    }

    /// The fork's first prompt made its file (ADR 0176): its own transcript replaces the parent's preview once it's
    /// read, so the conversation doesn't blink out.
    private func replaceForkPreview(_ preview: TranscriptModel, path: String) {
        guard let parent = preview.preview?.parent, !preview.isBeingReplaced else { return }
        preview.isBeingReplaced = true
        let t = TranscriptModel(sessionID: preview.sessionID, fileURL: URL(fileURLWithPath: path))
        // The parent is known here; the index's guess could pick an older Session with the same prompts. It may not have read the
        // fork's lines yet: what the preview shows is what was copied.
        let shown = preview.rows.compactMap { if case .prompt(let uuid?, _) = $0 { uuid } else { nil } }
        let copied = ((try? store.forkOrigin(of: t.sessionID)) ?? nil)?.copiedPrompts ?? []
        t.forkOrigin = ForkOrigin(parent: parent, copiedPrompts: copied.union(shown))
        t.forkParentTitle = preview.forkParentTitle
        Task {
            await t.refresh()
            guard transcript === preview else { return }
            transcript = t
            t.startWatching()
        }
    }

    /// The "Forked from" line's link (ADR 0176): opens the parent, in its Workspace.
    func openForkParent(_ parent: SessionID) {
        if let ws = (try? store.assignment(of: parent))??.workspaceId, ws != currentWorkspaceID { switchWorkspace(ws) }
        select(parent)
    }

    // MARK: Running (headless, ADR 0027)

    /// The JSONL path the CLI will use: `<projects>/<cwd with non-alphanumerics as "-">/<id>.jsonl` (cli-facts).
    static func transcriptURL(projects: URL, cwd: URL, id: SessionID) -> URL {
        let encoded = String(cwd.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return projects.appending(path: encoded).appending(path: "\(id.rawValue).jsonl")
    }

    /// Starts a new Session in `cwd`. Nothing runs until the first prompt is sent.
    func newSession(in cwd: URL) {
        startNewSession(folder: cwd)
    }

    // MARK: New Sessions and their folders (ADR 0047)

    /// Opens a new Session in the composer. Its folder (nil: No folder) and Section stay a draft, changeable in
    /// the composer, until the first prompt is sent.
    @discardableResult
    func startNewSession(folder: URL?, section: Int64? = nil) -> SessionID {
        let id = SessionLaunch.newSession().sessionID
        drafts[id] = NewSessionDraft(folder: folder, sectionID: section, repo: folder.flatMap(GitRepo.find(containing:)))
        harnesses.begin(id, with: harnesses.lastPicked)
        sessionAccounts[id] = workspaceAccount(harness(of: id)).id
        if let folder { newSessions[id] = folder }
        select(id)
        return id
    }

    /// The top bar's + and ⌘N: preselects the folder picked last in this Workspace (ADR 0185).
    func newSessionFromTopBar() {
        startNewSession(folder: preselectedFolder(in: currentWorkspaceID))
    }

    /// A Section's +: the Section's remembered folder, else its repo; the Session files into that Section.
    func newSession(inSection section: SectionRecord) {
        startNewSession(folder: (section.defaultFolder ?? section.repoPath).map { URL(fileURLWithPath: $0) }, section: section.id)
    }

    /// Changes a draft's folder (the composer's folder chip). The transcript path follows the folder.
    func setDraftFolder(_ folder: URL?, for id: SessionID) {
        guard drafts[id] != nil else { return }
        drafts[id]?.folder = folder
        drafts[id]?.repo = folder.flatMap(GitRepo.find(containing:))
        drafts[id]?.branch = nil
        drafts[id]?.worktree = false
        newSessions[id] = folder
        rememberPick(folder)
        if let folder { rememberFolder(folder) }
        if selectedSessionID == id { transcript = TranscriptModel(sessionID: id, fileURL: draftTranscriptURL(id)) }
    }

    /// Where a draft's transcript will appear (a path that doesn't exist yet for No folder).
    private func draftTranscriptURL(_ id: SessionID) -> URL {
        newSessions[id].map { transcriptURL(cwd: $0, id: id) }
            ?? paths.support.appending(path: "Drafts/\(id.rawValue).jsonl")
    }

    /// Fixes a draft before its first launch: No folder gets its own scratch folder (in the app's support
    /// folder, never under ~/.claude), and the Session is filed: into the Section it was started from, else into
    /// the folder's Section (created when missing), else into "No folder".
    func commitDraft(_ id: SessionID) {
        fileFork(id)
        guard let draft = drafts.removeValue(forKey: id) else { return }
        let cwd: URL
        if let folder = draft.folder {
            cwd = draft.worktreePath ?? folder
        } else {
            cwd = paths.scratch.appending(path: "\(Date().formatted(.iso8601.year().month().day()))-\(id.rawValue.prefix(8))")
            try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        }
        newSessions[id] = cwd
        driver(of: id).commit(id)
        if selectedSessionID == id, draft.folder == nil || draft.worktreePath != nil {
            transcript = TranscriptModel(sessionID: id, fileURL: transcriptURL(cwd: cwd, id: id))
        }
        rememberPick(draft.folder)
        if let folder = draft.folder { rememberFolder(folder) }
        guard let ws = currentWorkspaceID else { return }
        if let section = draft.sectionID {
            moveSession(id, toSection: section)
            try? store.setDefaultFolder(draft.folder.map { PathNormalizer.normalize($0.path) }, ofSection: section)
        } else if let folder = draft.folder {
            let path = PathNormalizer.normalize(folder.path)
            if (try? store.sections(of: ws).first(where: { $0.repoPath == path })) == nil { try? store.addRepo(path, to: ws) }
            if let section = try? store.sections(of: ws).first(where: { $0.repoPath == path }), let sid = section.id {
                moveSession(id, toSection: sid)
            }
        } else if let section = try? store.customSection(named: Self.noFolderSectionName, in: ws), let sid = section.id {
            moveSession(id, toSection: sid)
        }
    }

    /// A fork made here joins its parent's Section at its first prompt (ADR 0049: only Sessions started in the
    /// app or imported are in a Workspace).
    private func fileFork(_ id: SessionID) {
        guard forksToFile.remove(id) != nil, let parent = pendingForks[id]?.from,
              let section = (try? store.assignment(of: parent)) ?? nil else { return }
        moveSession(id, toSection: section.sectionId)
    }

    static let noFolderSectionName = "No folder"

    /// Where a draft will be filed, for the jump bar: its Section, the folder's Section (made at the first
    /// prompt if missing) or No folder.
    func draftSectionName(_ id: SessionID) -> String? {
        guard let draft = drafts[id] else { return nil }
        if let sid = draft.sectionID { return sidebar.sections.first { $0.id == sid }?.record.name }
        guard let folder = draft.folder else { return Self.noFolderSectionName }
        let path = PathNormalizer.normalize(folder.path)
        return sidebar.sections.first { $0.record.repoPath == path }?.record.name ?? folder.lastPathComponent
    }

    /// A No-folder Session's folder: ours (`Scratch/`) or the desktop app's (cli-facts, "Desktop No folder").
    func isScratchFolder(_ path: String) -> Bool {
        path.hasPrefix(paths.scratch.path + "/") || path.contains("/Application Support/Claude/scratch-workspaces/")
    }

    /// The folder the top bar's + preselects in a Workspace (nil: No folder; ADR 0185): the one picked last there. With
    /// no pick yet, the one picked last anywhere if it's one of the Workspace's folders, else its first Section's.
    func preselectedFolder(in workspace: Int64?) -> URL? {
        func url(_ path: String) -> URL? { path.isEmpty ? nil : URL(fileURLWithPath: path) }
        let anywhere = defaults.string(forKey: "lastPickedFolder") ?? ""
        guard let ws = workspace else { return url(anywhere) }
        if let picked = lastPickedFolders["\(ws)"] { return url(picked) }
        let folders = ((try? store.sections(of: ws)) ?? []).compactMap(\.repoPath)
        if !anywhere.isEmpty, folders.contains(PathNormalizer.normalize(anywhere)) { return url(anywhere) }
        return folders.first.flatMap(url)
    }

    /// By Workspace ID; an empty path is No folder.
    private var lastPickedFolders: [String: String] {
        defaults.dictionary(forKey: "lastPickedFolders") as? [String: String] ?? [:]
    }

    private func rememberPick(_ folder: URL?) {
        defaults.set(folder?.path ?? "", forKey: "lastPickedFolder")
        guard let ws = currentWorkspaceID else { return }
        defaults.set(lastPickedFolders.merging(["\(ws)": folder?.path ?? ""]) { $1 }, forKey: "lastPickedFolders")
    }

    private func rememberFolder(_ folder: URL) {
        var list = defaults.stringArray(forKey: "recentFolders") ?? []
        list.removeAll { $0 == folder.path }
        list.insert(folder.path, at: 0)
        defaults.set(Array(list.prefix(12)), forKey: "recentFolders")
    }

    /// Folders for the composer's folder chip: picked recently, then the Workspace's repos, then folders of
    /// recent Sessions. Scratch folders of No-folder Sessions are left out.
    func folderChoices() -> [String] {
        var seen = Set<String>()
        let workspaceRepos = currentWorkspaceID.flatMap { try? store.repos(of: $0) } ?? []
        let recent = (try? store.recentFolders(limit: 20, excluding: paths.scratch.path)) ?? []
        return ((defaults.stringArray(forKey: "recentFolders") ?? []) + workspaceRepos + recent)
            .filter { !$0.hasPrefix(paths.scratch.path) && seen.insert($0).inserted }
    }

    /// Takes a Session out of the current Workspace (it goes back to Unsorted, ADR 0047, 0049).
    func removeFromWorkspace(_ id: SessionID) {
        guard let ws = currentWorkspaceID else { return }
        try? store.removeSession(id, fromWorkspace: ws)
    }

    /// Starts a fork of `parent` in the composer (ADR 0039). `message` (a line's uuid) forks from there,
    /// dropping what came after it. `draft` and `images` go into the composer (a fork from your message, ADR 0059); with a
    /// draft and no `message` (your first message) there's nothing to keep, so it's a new Session in the same
    /// folder. Nothing runs until the first prompt is sent.
    func forkSession(_ parent: SessionID, at message: String? = nil, draft: String? = nil, images: [ShownImage] = []) {
        Task { await fork(parent, at: message, draft: draft, images: images) }
    }

    func fork(_ parent: SessionID, at message: String? = nil, draft: String? = nil, images: [ShownImage] = []) async {
        guard let cwd = cwd(of: parent) else { processStatus = "Couldn't fork: the Session's folder is unknown."; return }
        let id: SessionID
        if draft != nil, message == nil {
            id = startNewSession(folder: cwd, section: (try? store.assignment(of: parent))??.sectionId)
            // The parent's agent, whichever was picked last for new Sessions.
            harnesses.begin(id, with: harness(of: parent))
            driver(of: id).inherit(from: parent, to: id, as: .fork)
        } else {
            let point: ForkPoint
            do { point = try await driver(of: parent).forkPoint(of: parent, at: message, in: transcriptURL(of: parent)) } catch {
                processStatus = (error as? HarnessRefusal)?.reason ?? "Couldn't fork: \(error)"
                return
            }
            id = SessionLaunch.newSession().sessionID
            harnesses.set(harness(of: parent), of: id)
            driver(of: id).inherit(from: parent, to: id, as: .fork)
            newSessions[id] = cwd
            pendingForks[id] = PendingFork(from: parent, point: point)
            forksToFile.insert(id)
            select(id)
        }
        fillComposer(draft, images)
    }

    /// The message a fork starts from goes into the composer.
    func fillComposer(_ draft: String?, _ images: [ShownImage]) {
        if let draft { composerPrefill = draft }
        if !images.isEmpty, let id = selectedSessionID { Task { await bringBackImages(images, to: id) } }
    }

    // MARK: Rewind and edit (ADR 0059)

    /// A rewind waiting for its prompt: the next launch continues from `anchor` (`--resume-session-at`), and
    /// the transcript hides `hidden` until the CLI writes the new branch. For Codex `anchor` is the first turn to take away
    /// (`thread/revert`), and `hidden` lasts until its new file is shown (ADR 0221).
    struct PendingRewind: Equatable {
        var anchor: String
        var hidden: Range<ByteOffset>
        var promptText: String
    }

    var pendingRewinds: [SessionID: PendingRewind] = [:]
    /// Sessions whose goal is being told how commands ended.
    @ObservationIgnored var tellingGoals: Set<SessionID> = []

    /// The rewind the user is asked to confirm.
    struct RewindRequest: Identifiable {
        let id = UUID()
        var session: SessionID
        var row: TranscriptRow
        var promptUUID: String?
        var anchor: String
        var text: String
        var images: [ShownImage] = []
        /// The CLI saved a file checkpoint for this message, so code can be restored too.
        var canRestoreCode: Bool
    }

    var rewindRequest: RewindRequest?

    /// Rewind and Edit need the Session idle, with its transcript, and not running in the terminal (the flag
    /// is `-p` only).
    func canRewind(_ id: SessionID) -> Bool {
        // The database read last: the transcript asks on every update while a reply streams in, when a running turn
        // already says no.
        guard runtimes[id]?.isTurnActive != true, terminals[id]?.isProcessRunning != true else { return false }
        return driver(of: id).canRewind(id)
    }

    static let rewindRefusal = "Couldn't rewind: wait for the turn to finish, and switch back from the terminal."

    /// Where a rewind to before `row` (a prompt) continues from. Nil when it can't, with the reason shown.
    private func rewindAnchor(_ id: SessionID, before row: TranscriptRow) async -> String? {
        guard canRewind(id), let t = transcript, t.sessionID == id, let index = t.rows.firstIndex(of: row), index > 0 else {
            processStatus = Self.rewindRefusal
            return nil
        }
        do { return try await driver(of: id).rewindPoint(before: index, in: t) } catch {
            processStatus = (error as? HarnessRefusal)?.reason ?? "Couldn't rewind: \(error)"
            return nil
        }
    }

    /// Opens the editor, unless the message can't be rewound to: better said before the user types.
    func startEdit(_ id: SessionID, prompt row: TranscriptRow, open: @escaping () -> Void) {
        guard !has(.rewindsToAnyMessage, id) else { return open() }
        Task { if await rewindAnchor(id, before: row) != nil { open() } }
    }

    /// Asks before rewinding to before `row` (a prompt).
    func requestRewind(_ id: SessionID, before row: TranscriptRow) {
        guard let t = transcript, t.sessionID == id, let text = t.promptText(of: row) else { return }
        let uuid: String? = if case .prompt(let u, _) = row { u } else { nil }
        let url = t.fileURL
        let images = t.promptImages(of: row)
        Task {
            guard let anchor = await rewindAnchor(id, before: row) else { return }
            let restorable = has(.restoresFiles, id)
                ? await Task.detached { uuid.map { FileRewind.hasCheckpoint(transcript: url, promptUUID: $0) } ?? false }.value : false
            rewindRequest = RewindRequest(session: id, row: row, promptUUID: uuid, anchor: anchor, text: text, images: images,
                                          canRestoreCode: restorable)
        }
    }

    /// Rewinds: optionally restores the files (`--rewind-files`), stops the idle process, hides the rest of the
    /// conversation and puts the message back in the composer. The CLI writes nothing until the next prompt.
    @discardableResult
    func confirmRewind(_ r: RewindRequest, restoreCode: Bool, prefill: Bool = true) async -> Bool {
        guard canRewind(r.session), let cwd = cwd(of: r.session) else {
            processStatus = "Couldn't rewind: wait for the turn to finish, and switch back from the terminal."
            return false
        }
        // The idle process goes first: the file rewind is a second `claude` on the same Session, and the
        // supervisor allows one process per Session (it refused with `alreadyRunning`).
        if let rt = runtimes[r.session], rt.runner.isProcessRunning {
            noteCommandsEnding(in: r.session)
            await rt.runner.shutdown()
            services.pool.remove(r.session)
        }
        runtimes[r.session]?.clearInFlight()
        if restoreCode, let uuid = r.promptUUID {
            let services = await readyServices()
            guard let executable = services.executable else { processStatus = "Couldn't restore code: \(LaunchError.claudeNotFound)"; return false }
            do {
                try await FileRewind.run(session: r.session, promptUUID: uuid, cwd: cwd, supervisor: services.supervisor, executable: executable,
                                         environment: services.environment.values, accountEnvironment: account(of: r.session).config.environment)
            } catch FileRewind.Failure.refused(let message) {
                processStatus = "Couldn't restore code: \(message)"
                return false
            } catch {
                processStatus = "Couldn't restore code: \(error)"
                return false
            }
        }
        if processStatus?.hasPrefix("Couldn't restore code") == true || processStatus?.hasPrefix("Couldn't rewind") == true { processStatus = nil }
        restartForRemoteControl(r.session)
        let hidden = transcript?.sessionID == r.session ? transcript!.rangeHidden(from: r.row) : r.row.firstOffset..<(r.row.firstOffset + 1)
        pendingRewinds[r.session] = PendingRewind(anchor: r.anchor, hidden: hidden, promptText: r.text)
        if transcript?.sessionID == r.session { transcript?.hide(hidden) }
        goals.forgetOutcomes(of: r.session, from: UInt64(hidden.lowerBound))
        if prefill {
            composerPrefill = r.text
            await bringBackImages(r.images, to: r.session)
        }
        return true
    }

    /// Undoes a rewind that hasn't been sent: the conversation shows again and continues where it was.
    /// (Restored files stay restored.)
    func undoRewind(_ id: SessionID) {
        guard pendingRewinds.removeValue(forKey: id) != nil else { return }
        if transcript?.sessionID == id { transcript?.unhide() }
    }

    /// Sends an edited message: rewinds the conversation (not the code) to before it, then sends the new text with
    /// the message's images (ADR 0182). An image that can't be read stops it before anything is rewound.
    func edit(_ id: SessionID, prompt row: TranscriptRow, text: String) async {
        guard let t = transcript, t.sessionID == id, let anchor = await rewindAnchor(id, before: row) else { return }
        let shown = t.promptImages(of: row)
        let images = shown.isEmpty ? [] : await ShownImage.originals(of: shown)
        guard images.count == shown.count else {
            processStatus = "Couldn't send the edit: an image of the message can't be read."
            return
        }
        let request = RewindRequest(session: id, row: row, promptUUID: nil, anchor: anchor, text: text, canRestoreCode: false)
        guard await confirmRewind(request, restoreCode: false, prefill: false) else { return }
        if text.hasPrefix("/goal ") { return await setGoal(String(text.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines), for: id) }
        await send(text, images: images)
    }

    /// A Session's name for UI copy: the one given in the app (ADR 0187), else its title, else its first prompt.
    func title(of id: SessionID) -> String {
        sidebar.names[id.rawValue] ?? (try? store.session(id))??.displayName ?? "Session"
    }

    /// The open Session's name; nil before its first prompt.
    var selectedSessionName: String? { selectedSession.map { sidebar.names[$0.id] ?? $0.displayName } }

    /// Opens the Rename dialog with the Session's name filled in.
    func startRenaming(_ id: SessionID) {
        renameText = title(of: id)
        renamingSession = id
    }

    /// Names a Session in the app only; nil or blank goes back to its own title (ADR 0187).
    func renameSession(_ id: SessionID, to name: String?) {
        do { try store.renameSession(id, to: name) } catch { processStatus = "Couldn't rename the Session: \(error.localizedDescription)" }
    }

    /// A Session can be forked once its transcript exists (not a new or pending Session).
    func canFork(_ id: SessionID?) -> Bool {
        guard let id else { return false }
        // The selected Session's row is observed already: the menu bar asks on every update.
        if selectedSession?.id == id.rawValue { return true }
        return (try? store.session(id)) != nil || (newSessions[id] != nil && transcriptExists(id))
    }

    func runtime(for id: SessionID?) -> SessionRuntime? { id.flatMap { runtimes[$0] } }

    var selectedRuntime: SessionRuntime? { runtime(for: selectedSessionID) }

    /// A prompt sent before its Session's runtime exists, shown at once while the process is prepared (the
    /// shell's PATH, read once per launch, takes ~1 s; ADR 0171), until the runtime's own pending prompt takes over.
    struct StartingPrompt: Equatable {
        var text: String
        var images: [ShownImage]
    }
    var startingPrompts: [SessionID: StartingPrompt] = [:]

    /// Sends a prompt from the composer: starts (or resumes) the Session's process if needed.
    func send(_ prompt: String, images: [PromptImage] = []) async { await start(prompt, images: images, nil) }

    /// Sends `prompt`, or starts `operation`, which `prompt` is the command for.
    private func start(_ prompt: String, images: [PromptImage] = [], _ operation: (AgentOperation, instructions: String)?) async {
        guard let id = selectedSessionID else { return }
        /// The Session's transcript; starting can replace it (a draft's folder, a fork, Codex's file).
        var shown: TranscriptModel? { transcript?.sessionID == id ? transcript : nil }
        let startsTurn = runtimes[id]?.isTurnActive != true
        let hasLine = operation?.0 != .compact  // that leaves only its marker
        if runtimes[id]?.runner.isProcessRunning != true {
            shown?.notePromptSent()
            if hasLine { startingPrompts[id] = StartingPrompt(text: prompt, images: images.compactMap(ShownImage.pending)) }
        }
        do {
            let rt = try await ensureRuntime(id)
            forgetFailedStart()
            startingPrompts[id] = nil  // `rt.send` shows it as its pending prompt, in the same main-actor step
            if let (operation, instructions) = operation {
                shown?.notePromptSent()  // cleared when the turn ends, line or not
                let target = operation == .review ? await reviewTarget(instructions, in: id) : nil
                await rt.perform(operation, instructions: instructions, target: target, shownAs: hasLine ? prompt : nil,
                                 promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
                if rt.failure != nil { shown?.notePromptSent(false) }
                return
            }
            // What nested Sessions did meanwhile goes along, hidden (ADR 0205).
            let (withNotes, notes) = addingNotes(to: prompt, for: id)
            let (text, commandNotes) = prompt.hasPrefix("/") ? (withNotes, 0) : addingCommandNotes(to: withNotes, for: id)
            nested.noteTurns[id] = nil
            if startsTurn { shown?.notePromptSent() }
            await rt.send(text, images: images, shownAs: prompt, promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
            if rt.failure == nil { nested.remove(notes); commandNotesDelivered(commandNotes, to: id) } else if startsTurn { shown?.notePromptSent(false) }
        } catch {
            startingPrompts[id] = nil
            shown?.notePromptSent(false)
            processStatus = error is DraftCheckoutError ? "\(error)" : "Couldn't start \(agentName(id)): \(error)"
            // Nothing was sent: it goes back to the composer, unless the user is somewhere else by now.
            guard selectedSessionID == id else { return }
            composerPrefill = prompt
            attachImages(images)
        }
    }

    /// The user's decision on a request. A question the agent didn't wait for is answered with a message, which may have to
    /// start the process again.
    func respond(_ request: ToolPermissionRequest, _ decision: PermissionDecision, in rt: SessionRuntime) async {
        guard rt.question?.requestID == request.requestID else { return await rt.respond(request, decision) }
        rt.closeQuestion()
        guard let answer = request.answerMessage(decision) else { return }
        let id = rt.sessionID
        if id == selectedSessionID { return await send(answer) }
        if sideChatParents[id] != nil { return await sendToSideChat(id, answer) }
        do { await (try ensureRuntime(id)).send(answer, promptRows: 0) } catch {
            processStatus = "Couldn't answer \(title(of: id)): \(error)"
        }
    }

    func interrupt() async {
        if let id = selectedSessionID { stoppedByUser(id) }
        await selectedRuntime?.interrupt()
    }

    /// The branch or commit a review names, if git knows it in the Session's folder. Else its words say what to review: the
    /// harness would start on an unknown name all the same.
    private func reviewTarget(_ words: String, in id: SessionID) async -> ReviewTarget? {
        guard let target = ReviewTarget(words), let repo = cwd(of: id).flatMap(GitRepo.find(containing:)) else { return nil }
        return await repo.hasCommit(target.name) ? target : nil
    }

    /// Starts an operation between turns. While one runs the command goes back to the composer: the harness would stop the turn.
    private func perform(_ operation: AgentOperation, _ line: String, args: String) async {
        guard let id = selectedSessionID else { return }
        let refusal: String? = if runtimes[id]?.isTurnActive == true { "wait for the turn to finish, or stop it" }
            else if operation == .compact, isDraft(id) { "there’s nothing to compact yet" } else { nil }
        if let refusal {
            processStatus = "Couldn't run \(line): \(refusal)."
            composerPrefill = line
            return
        }
        await start(line, (operation, args))
    }

    /// Runs a command typed in the composer: `.prompt` handlers go to the Runner as a message, in the harness's spelling
    /// (it expands skills and custom commands itself); `.terminalFallback` runs it in the terminal,
    /// between turns only (ADR 0014).
    func run(_ entry: CommandEntry, args: String) async {
        let line = SlashCommandRules.serialize("/" + entry.name, args: args)
        // One picked before the Session's agent changed: the new one may have it too.
        guard commands(of: selectedSessionID)?.entries.contains(where: { $0.id == entry.id && $0.handler == entry.handler }) == true else {
            return await sendTyped(line)
        }
        commands.noteUsed(entry)
        switch entry.handler {
        case .prompt(let word): await send(SlashCommandRules.serialize(word, args: args))
        case .operation(let operation): await perform(operation, line, args: args)
        case .terminalFallback: await runInTerminal(line)
        case .intent(.switchModel):
            if args.isEmpty { showModelPicker = true } else { await switchModel(to: args) }
        case .nativeView(.context): await showContextReport()
        case .nativeView(.usage): await showUsageReport()
        case .nativeView(.mcp): mcpEditor = selectedSessionID.map(MCPEditorRequest.init)
        case .intent(.planMode): await planCommand(args: args)
        case .intent(.sideChat): await btw(args)
        case .intent(.goal): await goalCommand(args)
        case .intent, .nativeView: processStatus = "Couldn't run /\(entry.name): not available yet."
        }
    }

    /// Sends text that may start with `/name`: a known fallback command goes to the terminal; an unknown
    /// `/word` (no further slash, so not a path) goes to the terminal too (commands.md); anything else is a prompt.
    func sendTyped(_ text: String) async {
        if let id = selectedSessionID, drafts[id]?.worktree == true { drafts[id]?.task = text }
        if text.hasPrefix("/"), let commands = commands(of: selectedSessionID) {
            if let (entry, args) = SlashCommandRules.split(text, commands) {
                await run(entry, args: args)
                return
            }
            let token = text.dropFirst().prefix { !$0.isWhitespace }
            if has(.terminal, selectedSessionID), !token.isEmpty, !token.contains("/") {
                await runInTerminal(text)
                return
            }
        }
        // Finished `!` commands go with the prompt, in the TUI's tags (ADR 0068); diff comments in the
        // desktop app's format (ADR 0071).
        // Quotes go in front of the message in the desktop app's format (ADR 0110).
        // Code comments go before the message, also in the desktop app's format (ADR 0114).
        // Images go first, as image blocks (ADR 0170).
        let images = takingImages()
        await send(takingShell(into: takingQuotes(into: takingComments(into: text))), images: images)
    }

    /// Terminal fallback: switches the Session to the terminal (between turns) and runs `line` there.
    func runInTerminal(_ line: String) async {
        guard let id = selectedSessionID, has(.terminal, id) else { return }
        if runtimes[id]?.isTurnActive == true {
            processStatus = "Couldn't run \(line): wait for the turn to finish, or stop it."
            return
        }
        if let runner = terminals[id], runner.isProcessRunning {
            motion.animate { toggles.select(1, in: "mainSurface") }
            do { try await runner.send(line) } catch { processStatus = "Couldn't run \(line) in the terminal: \(error)" }
            return
        }
        let services = await readyServices()
        if let executable = services.executable, terminals[id] == nil {
            terminals[id] = EmbeddedTerminalRunner(
                launcher: SupervisedTerminalLauncher(supervisor: services.supervisor, executable: executable,
                                                     environment: services.environment.values, accountEnvironment: account(of: id).config.environment),
                lock: services.locks, attentionCenter: terminalCenter)
        }
        terminals[id]?.launchArguments = { [weak self] in self?.terminalLaunchArguments(for: $0) ?? [] }
        terminals[id]?.initialPrompt = line
        await openInTerminal()
    }

    /// The file being read to replace the shown transcript (`showMovedTranscript`).
    @ObservationIgnored var transcriptSwap: (file: URL, task: Task<Void, Never>)?

    /// The Session's running process, started if needed: the one way to start any harness's (ADR 0222).
    func ensureRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if outdatedProcesses.contains(id), await stopIdleProcess(of: id) { outdatedProcesses.remove(id) }
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        outdatedProcesses.remove(id)
        let driver = driver(of: id), services = await readyServices()
        try driver.checkInstalled(services)
        try await checkOutDraft(id)
        commitDraft(id)
        guard let cwd = cwd(of: id) else { throw LaunchError.unknownCwd }
        let start = try driver.prepareStart(of: id, services: services)
        let rt = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: cwd, runner: start.runner)
        rt.onResult = { [weak self] result in
            driver.turnEnded(id, result)
            if let self {
                // Before its pull requests are looked for: they're found by the branch (ADR 0217).
                if !has(.recordsBranch, id) { noteBranch(of: id) }
                if driver.connectors != nil { Task { await self.noteTurnEndedForMCP(id) } }
            }
            self?.pullRequests.turnEnded(id)
            self?.nestedTurnEnded(id, result)
            Task { await self?.settleNested() }
        }
        rt.onSettled = { [weak self] exited in
            if exited { self?.nestedProcessEnded(id) }
            Task { await self?.settleNested() }
            Task { await self?.startWaitingGoal(id) }
        }
        rt.onGoal = { [weak self] in self?.goalChanged($0, in: id) }
        rt.onState = { [weak self] in self?.runGoalClock(id, $0 == .running) }
        rt.onCommandStopped = { [weak self] in self?.noteStopped(command: $0, $1, in: id) }
        rt.onCommandEnded = { [weak self] in self?.commandEnded($0, $1, in: id) }
        driver.connect(rt, of: id)
        runtimes[id] = rt
        try await services.pool.start(start.runner, start.launch, cwd: cwd)
        pendingRewinds[id] = nil  // before another file shows: what it hides is a place in the old one
        let started = await driver.started(rt, of: id)
        // Before its file appears, so the index files it under this Session.
        if let thread = started.thread { try store.noteThread(thread, of: id, harness: harness(of: id)) }
        if let file = started.file { await transcriptMoved(to: file, of: id) }
        // Remote Control lasts as long as the process: a restart (rewind, MCP change, back from the terminal, a crash) turns it
        // back on.
        if remoteWanted.contains(id) { await enableRemoteControl(rt) }
        if driver.connectors != nil { Task { [weak self] in await self?.readMCPStatusAtStart(id) } }
        return rt
    }

    func transcriptExists(_ id: SessionID) -> Bool {
        if (try? store.session(id)) != nil { return true }
        guard let cwd = newSessions[id] else { return false }
        return FileManager.default.fileExists(atPath: transcriptURL(cwd: cwd, id: id).path)
    }

    /// The selected Session's folder, when known.
    var selectedSessionFolder: URL? { selectedSessionID.flatMap(cwd(of:)) }
    /// Sessions' folders as the index has them, read once: views ask on every render (the composer, the top bar, every
    /// prompt's file mentions as it's measured), and each ask was a database read. Cleared with each sidebar snapshot.
    @ObservationIgnored private var storedCwd: [SessionID: URL?] = [:]
    /// Indexed Sessions' Accounts, kept as long, for the same reason.
    @ObservationIgnored var storedAccounts: [SessionID: AccountKey] = [:]

    func cwd(of id: SessionID) -> URL? {
        if let c = newSessions[id] { return c }
        if let c = runtimes[id]?.cwd { return c }
        if let cached = storedCwd[id] { return cached }
        let c = (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
        storedCwd[id] = .some(c)  // a Session the index has no folder for is remembered too
        return c
    }

    // MARK: Terminal Strategy (ADR 0027: the backup; switching happens between turns)

    /// Terminal Runners by Session. Each owns its terminal view, so scrollback survives toggling.
    private(set) var terminals: [SessionID: EmbeddedTerminalRunner] = [:]
    /// The Session whose terminal is starting (the launching state).
    private(set) var launchingTerminal: SessionID?
    /// Attention states of terminal Sessions, from their program status (OSC 7501, ADR 0164). Nil until first use.
    @ObservationIgnored private var _terminalCenter: TerminalAttentionCenter?
    var terminalCenter: TerminalAttentionCenter {
        if let c = _terminalCenter { return c }
        let c = TerminalAttentionCenter()
        _terminalCenter = c
        return c
    }

    /// Terminal is the default Strategy for every Session (the billing safeguard, ADR 0027).
    var terminalByDefault: Bool {
        get { access(keyPath: \.terminalByDefault); return defaults.bool(forKey: "terminalByDefault") }
        set { withMutation(keyPath: \.terminalByDefault) { defaults.set(newValue, forKey: "terminalByDefault") } }
    }

    func terminal(for id: SessionID?) -> EmbeddedTerminalRunner? { id.flatMap { terminals[$0] } }

    /// Whether the selected Session shows its terminal (the `mainSurface` toggle's second child).
    var showsTerminal: Bool { toggles.selected("mainSurface") == 1 }

    /// "Open in terminal": stops the headless process (between turns only) and runs the TUI on the same Session.
    func openInTerminal() async {
        if let id = selectedSessionID {
            guard has(.terminal, id) else { processStatus = "Couldn't open the terminal: not available for \(agentName(id)) yet."; return }
            do { try await checkOutDraft(id) } catch { processStatus = "\(error)"; return }
            commitDraft(id)
        }
        guard let id = selectedSessionID, let cwd = cwd(of: id) else { return }
        if let rt = runtimes[id], rt.isTurnActive {
            processStatus = "Couldn't switch: a turn is running. Stop it or wait for it to finish."
            return
        }
        let services = await readyServices()
        guard let executable = services.executable else { processStatus = "Couldn't start claude: \(LaunchError.claudeNotFound)"; return }
        // The terminal can't continue from an earlier message (`--resume-session-at` is `-p` only).
        undoRewind(id)
        motion.animate { toggles.select(1, in: "mainSurface") }
        if terminals[id]?.isProcessRunning == true { return }
        launchingTerminal = id
        defer { launchingTerminal = nil }
        if let rt = runtimes[id], rt.runner.isProcessRunning {
            await rt.runner.shutdown()
            services.pool.remove(id)
        }
        let runner = terminals[id] ?? EmbeddedTerminalRunner(
            launcher: SupervisedTerminalLauncher(supervisor: services.supervisor, executable: executable,
                                                 environment: services.environment.values, accountEnvironment: account(of: id).config.environment),
            lock: services.locks, attentionCenter: terminalCenter)
        runner.launchArguments = { [weak self] in self?.terminalLaunchArguments(for: $0) ?? [] }
        terminals[id] = runner
        let launch: SessionLaunch = harnesses.claude.nextLaunch(of: id, after: runner)
        do {
            try await services.pool.start(runner, launch, cwd: cwd)
        } catch {
            processStatus = "Couldn't start the terminal: \(error)"
        }
    }

    /// Back to the native composer: stops the TUI; the next prompt resumes headless.
    func closeTerminal() async {
        guard let id = selectedSessionID else { return }
        motion.animate { toggles.select(0, in: "mainSurface") }
        if let runner = terminals[id], runner.isProcessRunning {
            await runner.shutdown()
            services.pool.remove(id)
        }
    }

    // MARK: Attention (principles.md, "Attention"; ADR 0016)

    /// The Session's Attention state from every signal: headless requests and turns, terminal program status
    /// (OSC 7501), and JSONL / registry activity for Sessions running elsewhere.
    func attention(of id: SessionID) -> AttentionState {
        let rt = runtimes[id]
        let terminal = _terminalCenter?.state(of: id) ?? .idle
        if waitsMidTurn(id) { return .needsYou }
        // A process run here says exactly when its turn ends; the CLI keeps appending to the JSONL for a few
        // seconds after, which the file signals would take for work (and then for a finish).
        let ownProcess = rt?.runner.isProcessRunning == true
        if rt?.isTurnActive == true || startingPrompts[id] != nil || terminal == .working || (!ownProcess && activity.isWorking(id)) { return .working }
        // Its goal waits for the user (ADR 0226), until they looked.
        if case .paused(_, needsUser: true)? = goals[id]?.state, rt?.unreviewed == true { return .needsYou }
        // The last turn stopped on a question only the user can answer (`wrap_up` with `blocked`, ADR 0144).
        if sidebar.blocked.contains(id.rawValue) || asksAfterTurn(id) { return .needsYou }
        let done = rt?.unreviewed == true || terminal == .doneUnreviewed || (!ownProcess && activity.finished.contains(id))
        // What the user is looking at in the key window counts as reviewed.
        if done, !(id == selectedSessionID && NSApp?.isActive == true) { return .doneUnreviewed }
        return .idle
    }

    /// A turn is still going: it runs, or it waits for an approval or a question mid-turn. Not a turn that ended
    /// blocked on the user's answer (ADR 0144): that one needs you too, but it's over, so its Next step card shows.
    func isTurnLive(_ id: SessionID) -> Bool {
        waitsMidTurn(id) || attention(of: id) == .working
    }

    /// Something in a running turn waits for the user: an approval or question, here or in a side chat.
    private func waitsMidTurn(_ id: SessionID) -> Bool {
        if runtimes[id]?.waitsMidTurn == true || _terminalCenter?.state(of: id) == .needsYou { return true }
        if nested.openOffer(of: id) != nil { return true }  // "New session / Do it here" (ADR 0205)
        // A side chat run here asks for approval through its Session (ADR 0074): it isn't in the sidebar.
        return sideChatParents.contains { $0.value == id && runtimes[$0.key]?.waitsMidTurn == true }
    }

    /// The agent's question outlived its turn, here or in a side chat.
    private func asksAfterTurn(_ id: SessionID) -> Bool {
        runtimes[id]?.question != nil || sideChatParents.contains { $0.value == id && runtimes[$0.key]?.question != nil }
    }

    /// Sessions that may have a non-idle state (everything else is idle by construction).
    var attentionCandidates: Set<SessionID> {
        Set(runtimes.keys).union(_terminalCenter?.attention.keys.map { $0 } ?? []).union(activity.live.keys)
            .union(activity.writing).union(activity.reported.values.joined()).union(activity.finished).union(sidebar.blocked.map(SessionID.init))
    }

    /// Sessions needing you outside the current Workspace (shown on the switcher).
    var needsYouElsewhere: Int {
        let here = Set(sidebar.sections.flatMap { $0.sessions.map(\.sessionID) })
        return needsYou.subtracting(here).count
    }

    /// Jumps to the next Session that needs you (⌘J), in sidebar order, wrapping around.
    func selectNextNeedsYou() {
        let order = sidebar.sections.flatMap { ordered($0.sessions) }.map(\.sessionID)
        let needing = needsYou
        guard !needing.isEmpty else { return }
        let ordered = order.filter(needing.contains) + needing.filter { !order.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        let start = selectedSessionID.flatMap { ordered.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        select(ordered[start % ordered.count])
    }

    // MARK: Stable ordering

    /// Positions are frozen once seen: nothing reorders while you look. A Session moves only when its
    /// Attention state group changes, or when you re-sort on request.
    @ObservationIgnored private var frozenOrder: [String: Int] = [:]
    @ObservationIgnored private var topOrder = 0
    private(set) var sortGeneration = 0

    func ordered(_ sessions: [SessionSummary]) -> [SessionSummary] {
        // First sight: the Sessions not seen yet go above every one seen so far, among themselves in the query
        // order (newest activity first). At launch that is the whole list, so the newest is on top.
        let unseen = sessions.filter { frozenOrder[$0.id] == nil }
        let base = frozenOrder.isEmpty ? 0 : topOrder - unseen.count
        for (i, s) in unseen.enumerated() { frozenOrder[s.id] = base + i }
        if !unseen.isEmpty { topOrder = min(topOrder, base) }
        func rank(_ s: SessionSummary) -> Int {
            switch attention(of: s.sessionID) { case .needsYou: 0; case .working: 1; case .doneUnreviewed: 2; case .idle: 3 }
        }
        let indexed = sessions.enumerated().map { ($0.element, $0.offset) }
        return indexed.sorted { a, b in
            let ra = rank(a.0), rb = rank(b.0)
            if ra != rb { return ra < rb }
            let fa = frozenOrder[a.0.id]!, fb = frozenOrder[b.0.id]!
            return fa != fb ? fa < fb : a.1 < b.1
        }.map(\.0)
    }

    /// "Sort by recent activity": re-freeze positions from the index order.
    func resort() {
        frozenOrder = [:]
        topOrder = 0
        var i = 0
        for s in sidebar.sections.flatMap(\.sessions) { frozenOrder[s.id] = i; i += 1 }
        sortGeneration += 1
    }

    // MARK: Badge and notification (needs you only)

    /// The Sessions that need you, as of the last `updateAttentionSignals`. Views that only show this read it, not
    /// the signals behind it, so they don't re-render on every change of those.
    private(set) var needsYou: Set<SessionID> = []
    @ObservationIgnored private var soundTracker = AttentionSoundTracker()
    @ObservationIgnored lazy var soundPlayer = AttentionSoundPlayer()

    /// Runs `updateAttentionSignals` now and whenever a signal it reads changes (`start` also runs it when the app
    /// becomes active or not).
    func startAttentionSignals() {
        withObservationTracking { updateAttentionSignals() } onChange: { [weak self] in
            Task { @MainActor in self?.startAttentionSignals() }
        }
    }

    func updateAttentionSignals() {
        let needing = attentionCandidates.filter { attention(of: $0) == .needsYou }
        let badge = needing.isEmpty ? nil : "\(needing.count)"
        if let tile = NSApp?.dockTile, tile.badgeLabel != badge { tile.badgeLabel = badge }
        let fresh = needing.subtracting(needsYou)
        if needing != needsYou { needsYou = needing }
        // Notify only when the user isn't already looking at that Session.
        for id in fresh where !(NSApp?.isActive == true && id == selectedSessionID) { notify(id) }
        // Sounds only for Sessions this app runs (ADR 0069): one running in another terminal finishes there,
        // where the user is watching it.
        let ours = Set(runtimes.keys).union(terminals.keys)
        let done = Set(attentionCandidates.filter { ours.contains($0) && attention(of: $0) == .doneUnreviewed })
        let looking = NSApp?.isActive == true ? selectedSessionID : nil
        if let sound = soundTracker.update(needing: needing.intersection(ours), done: done, looking: looking),
           Bundle.main.bundleIdentifier != nil {  // unit tests run without an app bundle
            soundPlayer.play(sound)
        }
        // A turn that ends while you look at its Session is reviewed: it mustn't turn "done" once you look away.
        if let looking { markReviewed(looking) }
    }

    /// Clears "done, not reviewed" from every signal (only what changed is written).
    func markReviewed(_ id: SessionID) {
        if _terminalCenter?.state(of: id) == .doneUnreviewed { _terminalCenter?.markReviewed(id) }
        if runtimes[id]?.unreviewed == true { runtimes[id]?.unreviewed = false }
        activity.markReviewed(id)
    }

    private func notify(_ id: SessionID) {
        guard Bundle.main.bundleIdentifier != nil else { return }  // unit tests run without an app bundle
        let center = UNUserNotificationCenter.current()
        let title = sidebar.names[id.rawValue] ?? (try? store.session(id))?.flatMap { $0.title ?? $0.firstPrompt } ?? "A Session"
        center.requestAuthorization(options: [.alert, .badge]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Needs you"
            content.body = String(title.prefix(120))
            content.threadIdentifier = id.rawValue
            center.add(UNNotificationRequest(identifier: "needs-you-\(id.rawValue)", content: content, trigger: nil))
        }
    }

    /// The user has seen the Session up to `offset` (the end, scrolled to the bottom while the window is key).
    func markSeen(_ id: SessionID, upTo offset: ByteOffset) {
        guard let current = selectedSession, current.id == id.rawValue, Int64(offset) > current.lastSeenOffset else { return }
        try? store.markSeen(id, upTo: offset)
    }

    public func switchWorkspace(_ id: Int64) {
        let old = currentWorkspaceID
        workspaceRecency[String(id)] = Date()
        defaults.set(workspaceRecency, forKey: "workspaceRecency")
        defaults.set(id, forKey: "selectedWorkspaceId")
        observeSidebar(workspaceId: id)
        // Against the Workspace now shown: an id that no longer exists shows the first one, a failed read the old one.
        if let old, old != currentWorkspaceID { offerToStopIdle(leaving: old) }
    }

    @discardableResult
    public func createWorkspace(name: String, repos: [String], accounts: [Int64] = [],
                                membership: MembershipRule = .chosen) throws -> WorkspaceRecord {
        var ws = try store.createWorkspace(name: name, repos: repos)
        if membership != .chosen {
            try store.setMembership(membership, of: ws.id!)
            ws.membership = membership.id
        }
        for account in accounts { try store.setWorkspaceAccount(ws.id!, to: account) }
        switchWorkspace(ws.id!)
        return ws
    }

    public func updateWorkspace(_ id: Int64, name: String, repos: [String], accounts: [Int64] = [],
                                membership: MembershipRule? = nil) throws {
        try store.renameWorkspace(id, to: name)
        if let membership { try store.setMembership(membership, of: id) }
        for account in accounts { try store.setWorkspaceAccount(id, to: account) }
        let current = Set(try store.repos(of: id))
        let wanted = Set(repos.map(PathNormalizer.normalize))
        for removed in current.subtracting(wanted) { try store.removeRepo(removed, from: id) }
        for added in wanted.subtracting(current) { try store.addRepo(added, to: id) }
    }

    public func deleteWorkspace(_ id: Int64) throws {
        try store.deleteWorkspace(id)
        if currentWorkspaceID == id { observeSidebar(workspaceId: nil) }
    }

    public func moveSession(_ id: SessionID, toSection section: Int64) {
        try? store.moveSession(id, toSection: section)
    }

    /// Moves a Section to another one's place. The sidebar shows it at once; the store's own update says the same.
    func moveSection(_ id: Int64, toPlaceOf target: Int64) {
        guard let from = sidebar.sections.firstIndex(where: { $0.id == id }),
              let to = sidebar.sections.firstIndex(where: { $0.id == target }), from != to else { return }
        sidebar.sections.insert(sidebar.sections.remove(at: from), at: to)
        try? store.moveSection(id, toPlaceOf: target)
    }

    /// One place up or down (VoiceOver's way to move a Section).
    func stepSection(_ id: Int64, by step: Int) {
        guard let from = sidebar.sections.firstIndex(where: { $0.id == id }),
              sidebar.sections.indices.contains(from + step) else { return }
        moveSection(id, toPlaceOf: sidebar.sections[from + step].id)
    }

    /// Sessions dropped on a Section (drag and drop in the sidebar): manual moves.
    func drop(_ ids: [String], onto section: Int64) -> Bool {
        for id in ids { moveSession(SessionID(id), toSection: section) }
        return !ids.isEmpty
    }

    func createSection(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let ws = currentWorkspaceID else { return }
        _ = try? store.createSection(named: trimmed, in: ws)
    }

    func renameSection(_ id: Int64, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        try? store.renameSection(id, to: trimmed)
    }

    func deleteSection(_ id: Int64) { try? store.deleteSection(id) }

    /// Entries for the Workspace switcher (the first Picker use).
    func workspacePickerEntries() -> [PickerEntry] {
        sidebar.workspaces.map { ws in
            let repos = (try? store.repos(of: ws.id!)) ?? []
            return PickerEntry(id: String(ws.id!), title: ws.name,
                               subtitle: repos.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "),
                               detail: "\(sidebar.sessionCounts[ws.id!] ?? 0)",
                               symbol: "square.stack.3d.up",
                               keywords: repos.joined(separator: " "), chosen: ws.id == sidebar.workspaceId)
        } + [PickerEntry(id: "new", title: "New Workspace…", symbol: "plus")]
    }
}

enum LaunchError: Error, CustomStringConvertible {
    case claudeNotFound, unknownCwd
    var description: String {
        switch self {
        case .claudeNotFound: "The claude command wasn't found (checked PATH, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin)."
        case .unknownCwd: "This Session's folder isn't known yet."
        }
    }
}

// MARK: Quitting

extension AppModel {
    /// Stops every running `claude` (the Runners' graceful shutdown: end of input, SIGTERM, then SIGKILL to
    /// the process group) before the app quits. Nothing to do when nothing was ever spawned.
    public func prepareToQuit() async {
        guard let services = _servicesIfCreated else { return }
        await stopMCPHelpers()
        for id in runtimes.keys { noteCommandsEnding(in: id) }
        async let terminals: Void = closeAllShellTerminals()
        await services.pool.shutdownAll()
        await terminals
    }
}

/// Holds quitting until running `claude` processes are stopped, at most `limit` (process-lifecycle.md,
/// "Shutdown"). Anything still alive after that is found by the reaper on the next launch.
@MainActor
public final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    public static let limit: Duration = .seconds(4)

    /// Created with the App, before any window or setting is read: carry data over from an earlier
    /// identity first (ADR 0080). The fonts warm up meanwhile, off the main thread (ADR 0166), and so does date
    /// formatting: the first format loads ICU's date patterns (~10 ms), which the sidebar rows' tooltips need for the
    /// window's first frame (ADR 0167).
    override public init() {
        // Thin scroll bars that show while scrolling, also with a mouse connected, when macOS would otherwise show wide
        // ones all the time in every panel. A registered default: System Settings' own choice ("Always") still wins.
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])
        BundledFonts.warmUp()
        DispatchQueue.global(qos: .userInitiated).async { _ = Date.now.formatted(date: .abbreviated, time: .shortened) }
        LegacyIdentityMigration.runAtLaunch()
        super.init()
    }

    /// Starts the updater (ADR 0127) once the app is up; it checks only if the user allowed it.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppUpdater.shared
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModel.current else { return .terminateNow }
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await model.prepareToQuit() }
                group.addTask { try? await Task.sleep(for: Self.limit) }
                await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

// MARK: Context meter

extension AppModel {
    /// Context windows learned from headless results, by model id (cli-facts: the JSONL lacks them).
    var learnedContextWindows: [String: Int] {
        (defaults.dictionary(forKey: "contextWindows") as? [String: Int]) ?? [:]
    }

    func learnContextWindows(_ windows: [String: Int]) {
        guard !windows.isEmpty else { return }
        var all = learnedContextWindows
        for (model, window) in windows where window > 0 { all[model] = window }
        defaults.set(all, forKey: "contextWindows")
        contextWindowsVersion += 1
    }

    /// The selected Session's prompt-cache estimate (the status strip's Cache row).
    var selectedCacheWarmth: CacheWarmth? {
        guard let r = selectedSession else { return nil }
        return CacheWarmth.from(ttl: r.cacheTTL, lastResponse: r.lastResponseAt,
                                usage: r.lastUsageJSON.flatMap { try? JSONDecoder().decode(Usage.self, from: Data($0.utf8)) })
    }

    /// Whose plan the card shows: the selected Session's, else the one a new Session would use (ADR 0227).
    var planUsageKey: AccountKey {
        selectedSessionID.map { driver(of: $0).accountKey(of: $0) } ?? workspaceAccount(harnesses.lastPicked).key
    }

    func learnPlanLimits(_ limits: PlanLimits, for id: SessionID) { setPlanLimits(limits, of: driver(of: id).accountKey(of: id)) }

    /// The latest reading of a login's limits (ADR 0052, 0109), from any of its Sessions' turns, a `/usage` the user typed, or a refresh.
    func setPlanLimits(_ limits: PlanLimits, of key: AccountKey) {
        let last = planLimits[key], new = limits.following(last)
        guard new != last else { return }
        planLimits[key] = new
        // They can come with every model call; between these, only their age changes.
        let saved = savedPlanLimits[key]
        guard saved?.windows != new.windows || saved?.owner != new.owner || new.observedAt.timeIntervalSince(saved?.observedAt ?? .distantPast) > 60 else { return }
        savePlanLimits()
    }

    /// Another login, or one without a plan.
    func forgetPlanLimits(of key: AccountKey) {
        guard planLimits.removeValue(forKey: key) != nil else { return }
        savePlanLimits()
    }

    private func savePlanLimits() {
        savedPlanLimits = planLimits
        let stored = Dictionary(uniqueKeysWithValues: planLimits.compactMap { key, value in (try? JSONEncoder().encode(value)).map { (key.text, $0) } })
        defaults.set(stored, forKey: "planLimitsByAccount")
    }

    /// Before there were two harnesses the keys were Claude Code's Account IDs, and before Accounts there was one value.
    static func storedPlanLimits(in d: UserDefaults) -> [AccountKey: PlanLimits] {
        var result: [AccountKey: PlanLimits] = [:]
        for (text, value) in d.dictionary(forKey: "planLimitsByAccount") ?? [:] {
            let old = Int64(text).map { AccountKey(Harness.accountsBeforeCodex, account: $0 == 1 ? nil : $0) }
            guard let key = AccountKey(text: text) ?? old, let data = value as? Data,
                  let limits = try? JSONDecoder().decode(PlanLimits.self, from: data) else { continue }
            result[key] = limits
        }
        if result.isEmpty, let old = d.data(forKey: "planLimits").flatMap({ try? JSONDecoder().decode(PlanLimits.self, from: $0) }) {
            result[AccountKey(Harness.accountsBeforeCodex)] = old
        }
        return result
    }

    /// The refresh button: asks the harness, without a model call and without saving a Session.
    func refreshPlanLimits() async {
        guard !refreshingPlanLimits else { return }
        refreshingPlanLimits = true
        defer { refreshingPlanLimits = false }
        let key = planUsageKey
        do {
            setPlanLimits(try await harnesses.driver(key.harness).readPlanLimits(key, services: await readyServices()), of: key)
        } catch {
            processStatus = "Couldn't read the plan limits: \((error as? HarnessRefusal)?.reason ?? "\(error)")"
        }
    }

    /// The selected Session's context use, from the index (what the transcript says fills it, else the last usage and
    /// the model) and the open transcript's compaction rows. Nil before the first reply.
    var contextUsage: ContextUsage? {
        _ = contextWindowsVersion
        guard let record = selectedSession else { return nil }
        let compactions = transcript?.rows.compactMap { row -> Int? in
            if case .compaction(_, _, let pre) = row { return pre } else { return nil }
        } ?? []
        if let tokens = record.contextTokens, let window = record.contextWindow {
            return ContextUsage(tokens: tokens, window: window, compactions: compactions)
        }
        guard let json = record.lastUsageJSON,
              let usage = try? JSONDecoder().decode(Usage.self, from: Data(json.utf8)) else { return nil }
        let tokens = ContextUsage.tokens(of: usage)
        let (window, assumed) = ContextWindows.window(for: record.model, learned: learnedContextWindows, tokens: tokens)
        return ContextUsage(tokens: tokens, window: window, windowIsAssumed: assumed,
                            compactions: compactions)
    }
}

// MARK: Changes (the side pane's Changes tab, ADRs 0145, 0196)

extension AppModel {
    /// Whether the side pane shows the Session's changes.
    var showsChanges: Bool { changesPanelOpen && changedFiles.mode == .session }

    /// Opens the Changes tab on the Session's changed files, and `path` (absolute, as the transcript names it) with
    /// its first change in view if given. Read-only.
    func showChanges(focus path: String? = nil) {
        toggles.sidePane.show(.changes)
        changedFiles.mode = .session
        if let path { changedFiles.openChange(ReviewText.relative(path, to: selectedSessionFolder)) }
        Task { await loadChanges() }
    }

    /// Opens the file of the diff shown in Changes as it is, in Files, with the lines in view in the middle.
    func openChangedFile() {
        guard let path = changedFiles.selected?.path else { return }
        showFile(path, line: changedFiles.middleLine)
    }

    /// Reads the changes off the main actor.
    func loadChanges() async {
        // `selectedSession` arrives a moment after a switch: until then it's still the last Session's record.
        guard let id = selectedSessionID, let url = selectedSession.flatMap({ $0.id == id.rawValue ? $0.url : nil }) ?? transcript?.fileURL
        else { changes = []; return }
        let found = await Task.detached(priority: .userInitiated) {
            (try? FileChanges.read(TranscriptFileReader(fileURL: url))) ?? []
        }.value
        guard selectedSessionID == id, found != changes else { return }
        changes = found
    }

    /// Files and lines the selected Session changed, for the header's count (nil until loaded).
    var changeTotals: (files: Int, added: Int, removed: Int)? {
        changes.map { c in (c.count, c.reduce(0) { $0 + $1.added }, c.reduce(0) { $0 + $1.removed }) }
    }
}

// MARK: Sections

extension AppModel {
    /// The Section holding the selected Session (nil for Unsorted or a new Session).
    var selectedSection: SidebarSnapshot.Section? {
        guard let selected = selectedSessionID else { return nil }
        // A fork that hasn't started yet sits in its parent's Section (ADR 0039).
        let id = pendingForks[selected]?.from ?? selected
        return sidebar.sections.first { $0.sessions.contains { $0.sessionID == id } }
    }
}

// MARK: Prompt history (M2 step 28)

extension AppModel {
    /// The project prompt history filters to: the selected Session's Section repo, else its cwd.
    var historyProject: String? { selectedSection?.record.repoPath ?? selectedSession?.cwd }

    /// History rows: recent prompts for an empty query, else FTS5 matches. The full prompt rides in
    /// `keywords` (Tab inserts it); the id is the Session to jump to.
    func historyEntries(_ query: String, allProjects: Bool) -> [PickerEntry] {
        let prefix = allProjects ? nil : historyProject
        let q = query.trimmingCharacters(in: .whitespaces)
        let hits = (try? q.isEmpty ? store.recentPrompts(limit: 60, cwdPrefix: prefix)
                                   : store.searchPrompts(q, limit: 60, cwdPrefix: prefix)) ?? []
        return hits.enumerated().map { i, hit in
            let firstLine = hit.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? hit.text
            let project = hit.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
            return PickerEntry(id: "\(hit.sessionId)#\(i)", title: String(firstLine.prefix(160)),
                               detail: [allProjects ? project : nil, hit.timestamp.map { RelativeTime.short($0) }].compactMap { $0 }.joined(separator: " · "),
                               keywords: hit.text)
        }
    }
}

// MARK: Leaving a Workspace (M2 step 30)

struct LeftBehind: Equatable {
    var workspaceName: String
    var sessions: [SessionID]
}

extension AppModel {
    /// Idle Runners (process alive, no turn in progress) whose Sessions belong to `workspace`.
    func idleRunners(in workspace: Int64) -> [SessionID] {
        guard let services = _servicesIfCreated else { return [] }
        return services.pool.runners.compactMap { id, runner in
            guard runner.currentState == .idle, !runner.hasRunningCommands, (try? store.assignment(of: id))?.workspaceId == workspace else { return nil }
            return id
        }.sorted { $0.rawValue < $1.rawValue }
    }

    func offerToStopIdle(leaving workspace: Int64) {
        let idle = idleRunners(in: workspace)
        guard !idle.isEmpty else { leftBehind = nil; return }
        let name = (try? store.workspaces())?.first { $0.id == workspace }?.name ?? "the last Workspace"
        motion.animate { leftBehind = LeftBehind(workspaceName: name, sessions: idle) }
    }

    /// The user said yes: shut those Runners down (only ones still idle; a turn may have started since).
    func stopLeftBehind() async {
        guard let offer = leftBehind, let services = _servicesIfCreated else { return }
        motion.animate { leftBehind = nil }
        for id in offer.sessions {
            guard let runner = services.pool.runner(for: id), runner.currentState == .idle, !runner.hasRunningCommands else { continue }
            await runner.shutdown()
            services.pool.remove(id)
        }
    }

    func keepLeftBehind() { motion.animate { leftBehind = nil } }
}

// MARK: Remote Control (ADR 0064)

extension AppModel {
    /// Whether the Session can turn Remote Control on: its harness has it, it has a conversation (not a draft) and adapts to the
    /// Strategy's capabilities (headless has `.remoteControl`; the terminal gets `--remote-control`).
    func canUseRemoteControl(_ id: SessionID?) -> Bool {
        guard let id, drafts[id] == nil, has(.remoteControl, id), services.executable != nil else { return false }
        return true
    }

    /// Turns Remote Control on or off. On starts the Session's process if needed and keeps it alive while idle;
    /// the link appears in the Session card.
    func setRemoteControl(_ on: Bool, for id: SessionID) async {
        if on {
            remoteWanted.insert(id)
            if let rt = runtimes[id], rt.runner.isProcessRunning {
                await enableRemoteControl(rt)
            } else if terminals[id]?.isProcessRunning != true {
                do { _ = try await ensureRuntime(id) } catch {
                    remoteWanted.remove(id)
                    processStatus = "Couldn't turn on Remote Control: \(error)"
                }
            }
            // A running terminal picks it up at its next start (`--remote-control`).
        } else {
            remoteWanted.remove(id)
            remoteLinks[id] = nil
            services.pool.pinned.remove(id)
            if let rt = runtimes[id], rt.runner.isProcessRunning {
                do { try await rt.claude?.setRemoteControl(false) } catch {
                    processStatus = "Couldn't turn off Remote Control: \(error)"
                }
            }
        }
    }

    func enableRemoteControl(_ rt: SessionRuntime) async {
        let id = rt.sessionID
        guard rt.capabilities.contains(.remoteControl) else { return }
        do {
            let link = try await rt.claude?.setRemoteControl(true)
            remoteLinks[id] = link?.sessionURL
            services.pool.pinned.insert(id)
        } catch {
            processStatus = "Couldn't turn on Remote Control: \(error)"
        }
    }

    /// Something a process only reads at its start has changed: the next message starts it again with that. Never stops work: not a turn, a
    /// goal (`running` from its first turn to its last), or commands that outlived their turn (ADR 0225). False: it goes on as it was.
    @discardableResult
    func stopIdleProcess(of id: SessionID) async -> Bool {
        guard let rt = runtimes[id], rt.runner.isProcessRunning else { return true }
        guard rt.runner.currentState == .idle, !rt.runner.hasRunningCommands else { return false }
        await rt.runner.shutdown()
        services.pool.remove(id)
        restartForRemoteControl(id)
        return true
    }

    /// After the app stopped an idle process for its own reasons, Remote Control comes back right away.
    func restartForRemoteControl(_ id: SessionID) {
        guard remoteWanted.contains(id), terminals[id]?.isProcessRunning != true else { return }
        Task { _ = try? await ensureRuntime(id) }
    }

    /// The terminal's flags: the headless ones plus `--remote-control` while it's on (the documented TUI flag).
    func terminalLaunchArguments(for id: SessionID) -> [String] {
        // The TUI has no control channel to carry App tools (ADR 0142).
        harnesses.claude.launchArguments(for: id, terminal: true) + (remoteWanted.contains(id) ? ["--remote-control"] : [])
    }
}

// MARK: Native built-ins (M2 step 32)

enum NativeReport: Identifiable {
    case context(JSONValue)
    case usage(String)
    var id: String { switch self { case .context: "context"; case .usage: "usage" } }
}

extension AppModel {
    /// `/context`: the CLI's own breakdown (`get_context_usage`). Starts the Session's process if needed.
    func showContextReport() async {
        guard let id = selectedSessionID else { return }
        guard has(.contextReport, id) else { processStatus = "Couldn't read the context: not available for \(agentName(id)) yet."; return }
        do {
            let rt = try await ensureRuntime(id)
            guard let report = try await rt.claude?.contextUsage() else { return }
            nativeReport = .context(report)
        } catch {
            processStatus = "Couldn't read the context: \(error)"
        }
    }

    /// `/usage`: sent headless; the CLI answers with a synthetic message (no API call), shown natively.
    func showUsageReport() async {
        guard selectedSessionID != nil else { return }
        awaitingUsage = true
        await send("/usage")
    }

    func syntheticText(_ text: String) {
        guard awaitingUsage else { return }
        awaitingUsage = false
        if let limits = PlanLimits(usageText: text) { setPlanLimits(limits, of: planUsageKey) }
        nativeReport = .usage(text)
    }
}

/// A new Session before its first prompt (ADR 0047).
struct NewSessionDraft: Equatable {
    /// nil: No folder (a scratch folder is made at the first prompt).
    var folder: URL?
    /// The Section it was started from (its +), if any.
    var sectionID: Int64?
    /// The folder's git repository, found when the folder is chosen. Nil outside git.
    var repo: GitRepo?
    /// The branch to work on; nil: whatever is checked out.
    var branch: String?
    /// Work in a new worktree made from the branch instead of switching the folder.
    var worktree = false
    /// What was typed as the first prompt, to name the worktree after.
    var task = ""
    /// The worktree made at the first prompt; the Session's cwd.
    var worktreePath: URL?
}

/// Why a new Session's branch couldn't be set up. Nothing was sent; the prompt goes back to the composer.
enum DraftCheckoutError: Error, CustomStringConvertible {
    case uncommitted(branch: String, folder: String)
    case busy(branch: String, folder: String)
    case detached
    case git(String, Error)

    var description: String {
        switch self {
        case let .uncommitted(branch, folder):
            "Couldn't switch \(folder) to \(branch): it has uncommitted changes. Commit or stash them, or choose New worktree."
        case let .busy(branch, folder):
            "Couldn't switch \(folder) to \(branch): another Session is running in it. Choose New worktree, or wait for it to stop."
        case .detached: "Couldn't make a worktree: no branch is checked out. Choose a branch first."
        case let .git(what, error): "\(what): \(error)"
        }
    }
}

// MARK: A new Session's branch (ADR 0060)

extension AppModel {
    /// Picks the branch (nil: keep what's checked out) and whether it gets its own worktree. Applied at the
    /// first prompt (`checkOutDraft`).
    func setDraftBranch(_ branch: String?, worktree: Bool, for id: SessionID) {
        guard let draft = drafts[id] else { return }
        drafts[id]?.branch = branch == draft.repo?.currentBranch && !worktree ? nil : branch
        drafts[id]?.worktree = worktree
    }

    /// Applies a draft's branch choice before its first launch: a worktree in the repo's `.claude/worktrees` (ADR 0204) on
    /// a new branch made from the chosen one (the folder untouched), or `git switch` in the folder, refused with uncommitted changes or
    /// while another Session of ours runs there. Throws before anything is launched or filed.
    func checkOutDraft(_ id: SessionID) async throws {
        guard let draft = drafts[id], draft.worktreePath == nil, let folder = draft.folder, let repo = draft.repo else { return }
        let current = repo.currentBranch
        if draft.worktree {
            guard let base = draft.branch ?? current else { throw DraftCheckoutError.detached }
            let name = RepoWorktrees.name(for: draft.task, fallback: base, suffix: String(id.rawValue.prefix(6)).lowercased())
            do {
                let path = try await repo.addWorktree(named: name, newBranch: "\(AppIdentity.name.lowercased())/\(name)", from: base)
                rememberWorktree(path)
                drafts[id]?.worktreePath = path
            } catch {
                throw DraftCheckoutError.git("Couldn't make a worktree from \(base)", error)
            }
            return
        }
        guard let branch = draft.branch, branch != current else { return }
        let name = folder.lastPathComponent
        if sessionRunning(in: repo.root, except: id) { throw DraftCheckoutError.busy(branch: branch, folder: name) }
        do {
            if try await repo.hasTrackedChanges() { throw DraftCheckoutError.uncommitted(branch: branch, folder: name) }
            try await repo.switchBranch(branch)
        } catch let error as DraftCheckoutError {
            throw error
        } catch {
            throw DraftCheckoutError.git("Couldn't switch \(name) to \(branch)", error)
        }
    }

    /// Whether one of our Sessions has a process in the checkout at `root` (headless or terminal). One in a worktree
    /// inside it doesn't count: it has its own branch.
    private func sessionRunning(in root: URL, except id: SessionID) -> Bool {
        let prefix = root.standardizedFileURL.path
        let running = runtimes.filter { $0.value.runner.isProcessRunning }.map(\.key)
            + terminals.filter { $0.value.isProcessRunning }.map(\.key)
        return running.contains { other in
            guard other != id, let path = cwd(of: other)?.standardizedFileURL.path else { return false }
            guard path == prefix || path.hasPrefix(prefix + "/") else { return false }
            return !RepoWorktrees.contains(String(path.dropFirst(prefix.count + 1)))
        }
    }
}
