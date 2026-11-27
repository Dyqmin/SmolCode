import AppCore
import AppKit
import CommandSystem
import Darwin
import Foundation
@preconcurrency import UserNotifications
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

    public var indexDatabase: URL { support.appending(path: "index.sqlite") }
    public var layouts: URL { support.appending(path: "Layouts") }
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
        return AppPaths(claudeProjects: home.appending(path: ".claude/projects"), support: standardSupport)
    }

    /// The standard paths, unless launched with `-claudeProjectsPath DIR` and `-supportPath DIR` (design work
    /// and screenshots on synthetic Sessions from `scripts/make-fixtures --showcase`).
    public static var launch: AppPaths {
        var paths = standard
        let d = UserDefaults.standard
        if let p = d.string(forKey: "claudeProjectsPath") { paths.claudeProjects = URL(fileURLWithPath: p) }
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
    public let toggles = ToggleState()
    public let motion = MotionSettings()
    let activity = ActivityMonitor()
    let commands = CommandsModel()

    public private(set) var sidebar = SidebarSnapshot()
    /// Only filled while the Unsorted group is expanded (memory follows what's visible).
    public private(set) var unsorted: [SessionSummary] = []
    public var unsortedExpanded = false { didSet { observeUnsorted() } }
    /// Automated runs (ADR 0036): listed under their parent Session while it's expanded.
    public private(set) var runs: [SessionID: [SessionSummary]] = [:]
    public private(set) var runsExpanded: Set<SessionID> = []
    /// The parent of the selected Session when it's an automated run.
    public private(set) var selectedRunParent: SessionID?
    /// Runs without a known parent, in the Temporary group.
    public private(set) var orphanRuns: [SessionSummary] = []
    public var temporaryExpanded = false { didSet { observeOrphanRuns() } }
    public private(set) var selectedSession: SessionRecord?
    public private(set) var selectedSessionID: SessionID?
    /// The open transcript (nil when nothing is selected).
    private(set) var transcript: TranscriptModel?
    /// "Since you last looked", built once when the Session opens (nil when nothing is new).
    private(set) var catchUp: CatchUp?
    public private(set) var indexing = false
    public private(set) var lastIndexError: String?

    /// Headless Runners by Session (only Sessions with a process, or one about to start).
    private(set) var runtimes: [SessionID: SessionRuntime] = [:]
    /// New Sessions chosen in the UI that have no JSONL yet: their cwd.
    private(set) var newSessions: [SessionID: URL] = [:]
    private(set) var processStatus: String?
    /// Bumped when a context window is learned, so the context meter re-reads the table.
    var contextWindowsVersion = 0
    /// The selected Session's changed files, loaded when the Changes view opens.
    var changes: [FileChange]?
    /// The file the Changes view scrolls to when it opens.
    var changesFocus: String?
    /// Bumped when a Session's MCP choice changes (the toolbar menu re-reads it).
    var mcpVersion = 0
    /// The model Picker (`/model` with no argument).
    var showModelPicker = false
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
    var showDebug = false
    /// The Workspace switcher popover (⇧⌘O).
    var showWorkspaceSwitcher = false
    /// The breadcrumb segment whose Picker is open (the Workspace one uses `showWorkspaceSwitcher`).
    var breadcrumbPicker: BreadcrumbSegment?
    /// The Workspace editor sheet (create or edit), opened from the switcher or the sidebar.
    var workspaceEditor: WorkspaceEditor.Mode?
    /// Idle `claude` processes of the Workspace just left, offered for stopping (M2 step 30). Nothing stops
    /// without the user's yes.
    var leftBehind: LeftBehind?
    @ObservationIgnored private var requestedWorkspaceID: Int64?
    /// Process services, created on first use: launching and browsing spawn nothing (principle 1).
    @ObservationIgnored private var _services: RunnerServices?
    var _servicesIfCreated: RunnerServices? { _services }
    var services: RunnerServices {
        if let s = _services { return s }
        let s = RunnerServices(support: paths.support)
        _services = s
        Task { await s.pool.runSweeps() }
        return s
    }

    /// When each Workspace was last switched to (Picker ranking).
    @ObservationIgnored private(set) var workspaceRecency: [String: Date] = [:]
    @ObservationIgnored private var watcher: ProjectsWatcher?
    @ObservationIgnored private var sidebarObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var unsortedObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var runObservations: [SessionID: AnyDatabaseCancellable] = [:]
    @ObservationIgnored private var orphanRunObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var selectionObservation: AnyDatabaseCancellable?
    @ObservationIgnored private let defaults = UserDefaults.standard
    static let unsortedLimit = 300

    public init(paths: AppPaths = .standard, inMemoryIndex: Bool = false) throws {
        self.paths = paths
        store = inMemoryIndex ? try SessionIndexStore() : try SessionIndexStore(path: paths.indexDatabase.path)
        indexer = SessionIndexer(store: store, projectsRoot: paths.claudeProjects)
        layouts = LayoutStore(folder: paths.layouts)
        if let saved = defaults.dictionary(forKey: "workspaceRecency") as? [String: Date] { workspaceRecency = saved }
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
        activity.start()
        startAttentionSignals()
        watcher = ProjectsWatcher(root: paths.claudeProjects) { [weak self] urls in
            Task { @MainActor in self?.activity.transcriptsChanged(urls) }
            Task {
                _ = try? await indexer.filesChanged(urls)
                _ = try? store.reassignSessions()
                await self?.consumeSelectedIfDirty()
            }
        }
        watcher?.start()
        Task { await indexInBackground() }
        // Orphans from a crash are killed (start time checked) and leaks audited. Reaping spawns nothing.
        // Only the copy holding the instance lock may reap: the audit would kill another copy's processes.
        do {
            instanceLock = try InstanceLock.acquire(file: paths.instanceLock)
            otherInstanceRunning = instanceLock == nil
        } catch {
            processStatus = "Couldn't check for another running copy (\(error)); skipped the reap and audit."
        }
        if otherInstanceRunning {
            processStatus = "Another copy of \(AppIdentity.name) is running; skipped the reap and audit."
        } else if ownsProcesses {
            Task { processStatus = await services.reapAndAudit() }
        }
        // Debugging and memory tests: `-openSession <id>` opens a Session at launch.
        if let id = defaults.string(forKey: "openSession") { select(SessionID(id)) }
    }

    // MARK: Observation

    private func observeSidebar(workspaceId: Int64?) {
        let observation = ValueObservation.tracking { db in try SessionIndexStore.sidebar(db, workspaceId: workspaceId) }
            .removeDuplicates()
        sidebarObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { [weak self] error in
            MainActor.assumeIsolated { self?.lastIndexError = String(describing: error) }
        } onChange: { [weak self] snapshot in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sidebar = snapshot
                let repos = snapshot.sections.compactMap(\.record.repoPath).map { URL(fileURLWithPath: $0) }
                self.commands.setRepos(repos)
            }
        }
    }

    private func observeUnsorted() {
        guard unsortedExpanded else {
            unsortedObservation = nil
            unsorted = []
            return
        }
        let observation = ValueObservation.tracking { db in try SessionIndexStore.unsorted(db, limit: Self.unsortedLimit) }
            .removeDuplicates()
        unsortedObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] rows in
            MainActor.assumeIsolated { self?.unsorted = rows }
        }
    }

    /// Shows or hides the automated runs under `parent`. Rows are fetched only while expanded.
    public func setRunsExpanded(_ parent: SessionID, _ expanded: Bool) {
        guard expanded != runsExpanded.contains(parent) else { return }
        guard expanded else {
            runsExpanded.remove(parent)
            runObservations[parent] = nil
            runs[parent] = nil
            return
        }
        runsExpanded.insert(parent)
        let observation = ValueObservation.tracking { db in try SessionIndexStore.runs(of: parent, db, limit: Self.unsortedLimit) }
            .removeDuplicates()
        runObservations[parent] = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] rows in
            MainActor.assumeIsolated { self?.runs[parent] = rows }
        }
    }

    private func observeOrphanRuns() {
        guard temporaryExpanded else {
            orphanRunObservation = nil
            orphanRuns = []
            return
        }
        let observation = ValueObservation.tracking { db in try SessionIndexStore.orphanRuns(db, limit: Self.unsortedLimit) }
            .removeDuplicates()
        orphanRunObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] rows in
            MainActor.assumeIsolated { self?.orphanRuns = rows }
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
                self.selectedSession = record
                if let record, let transcript = self.transcript, transcript.sessionID.rawValue == record.id {
                    Task { await transcript.refresh(size: record.size) }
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
            try store.reassignSessions()
            _ = try await indexer.consumeDirty()
            try store.reassignSessions()
        } catch {
            lastIndexError = String(describing: error)
        }
        // Indexing churns through many short-lived buffers. Hand the freed pages back so the steady-state
        // footprint reflects what's on screen, not the launch work (principles.md, memory budget).
        malloc_zone_pressure_relief(nil, 0)
    }

    /// The open Session's new bytes are consumed at once; others stay dirty until idle (read-model.md).
    func consumeSelectedIfDirty() async {
        guard let id = selectedSessionID, selectedSession?.dirty == true else { return }
        _ = try? await indexer.consume(id)
    }

    // MARK: Intents

    public func select(_ id: SessionID?) {
        guard id != selectedSessionID else { return }
        selectedSessionID = id
        toggles.select(id.map { terminalByDefault || terminals[$0]?.isProcessRunning == true ? 1 : 0 } ?? 0, in: "mainSurface")
        if let id { _terminalCenter?.markReviewed(id); runtimes[id]?.unreviewed = false; activity.markReviewed(id) }
        transcript?.stopWatching()
        transcript = nil
        catchUp = nil
        changes = nil
        selectedRunParent = nil
        observeSelection()
        guard let id else { return }
        guard let record = try? store.session(id) else {
            if let cwd = newSessions[id] {  // a new Session: its JSONL appears with the first prompt
                let t = TranscriptModel(sessionID: id, fileURL: Self.transcriptURL(projects: paths.claudeProjects, cwd: cwd, id: id))
                transcript = t
            } else {
                selectedSessionID = nil  // unknown ID (not indexed, not new): nothing to show
                observeSelection()
            }
            return
        }
        if record.isRun, let parent = record.runParentId.map(SessionID.init) {
            selectedRunParent = parent
            setRunsExpanded(parent, true)  // so the selected run is visible under its parent
        }
        let url = URL(fileURLWithPath: record.path)
        let t = TranscriptModel(sessionID: id, fileURL: url)
        transcript = t
        Task { await t.refresh() }
        t.startWatching()
        // The card covers [lastSeenOffset, end) as of opening, and stays put while the Session is open.
        let from = ByteOffset(record.lastSeenOffset)
        Task {
            let card = await Task.detached(priority: .userInitiated) { try? TranscriptFileReader(fileURL: url).catchUp(from: from) }.value
            guard selectedSessionID == id, let card, !card.isEmpty else { return }
            catchUp = card
        }
        Task { _ = try? await indexer.consume(id) }
    }

    // MARK: Running (headless, ADR 0027)

    /// The JSONL path the CLI will use: `<projects>/<cwd with non-alphanumerics as "-">/<id>.jsonl` (cli-facts).
    static func transcriptURL(projects: URL, cwd: URL, id: SessionID) -> URL {
        let encoded = String(cwd.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return projects.appending(path: encoded).appending(path: "\(id.rawValue).jsonl")
    }

    /// Starts a new Session in `cwd`. Nothing runs until the first prompt is sent.
    func newSession(in cwd: URL) {
        let launch = SessionLaunch.newSession()
        newSessions[launch.sessionID] = cwd
        select(launch.sessionID)
    }

    /// ⌘N: the Workspace's repo if there's exactly one, otherwise ask for a folder.
    func newSessionInteractive() {
        let repos = currentWorkspaceID.flatMap { try? store.repos(of: $0) } ?? []
        if repos.count == 1 { newSession(in: URL(fileURLWithPath: repos[0])); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder for the new Session"
        if let first = repos.first { panel.directoryURL = URL(fileURLWithPath: first) }
        if panel.runModal() == .OK, let url = panel.url { newSession(in: url) }
    }

    func runtime(for id: SessionID?) -> SessionRuntime? { id.flatMap { runtimes[$0] } }

    var selectedRuntime: SessionRuntime? { runtime(for: selectedSessionID) }

    /// Sends a prompt from the composer: starts (or resumes) the headless process if needed.
    func send(_ prompt: String) async {
        guard let id = selectedSessionID else { return }
        let promptRows = transcript?.rows.filter { if case .prompt = $0 { true } else { false } }.count ?? 0
        do {
            let rt = try await ensureRuntime(id)
            await rt.send(prompt, promptRows: promptRows)
        } catch {
            processStatus = "Couldn't start claude: \(error)"
        }
    }

    func interrupt() async {
        await selectedRuntime?.interrupt()
    }

    /// Runs a command typed in the composer: `.prompt` handlers go to the headless Runner as `/name args`
    /// (the CLI expands skills and custom commands itself); `.terminalFallback` runs it in the terminal,
    /// between turns only (ADR 0014).
    func run(_ entry: CommandEntry, args: String) async {
        commands.noteUsed(entry)
        let line = "/" + entry.name + (args.isEmpty ? "" : " " + args)
        switch entry.handler {
        case .prompt: await send(line)
        case .terminalFallback: await runInTerminal(line)
        case .intent(.switchModel):
            if args.isEmpty { showModelPicker = true } else { await switchModel(to: args) }
        case .nativeView(.context): await showContextReport()
        case .nativeView(.usage): await showUsageReport()
        case .intent, .nativeView: processStatus = "Couldn't run /\(entry.name): not available yet."
        }
    }

    /// Sends text that may start with `/name`: a known fallback command goes to the terminal; an unknown
    /// `/word` (no further slash, so not a path) goes to the terminal too (commands.md); anything else is a prompt.
    func sendTyped(_ text: String) async {
        if text.hasPrefix("/") {
            let token = String(text.dropFirst().prefix { !$0.isWhitespace })
            let args = String(text.dropFirst(token.count + 1)).trimmingCharacters(in: .whitespaces)
            if let entry = commands.entry(named: token) {
                await run(entry, args: args)
                return
            }
            if !token.isEmpty, !token.contains("/") {
                await runInTerminal(text)
                return
            }
        }
        await send(text)
    }

    /// Terminal fallback: switches the Session to the terminal (between turns) and runs `line` there.
    func runInTerminal(_ line: String) async {
        guard let id = selectedSessionID else { return }
        if runtimes[id]?.isTurnActive == true {
            processStatus = "Couldn't run \(line): wait for the turn to finish, or stop it."
            return
        }
        if let runner = terminals[id], runner.isProcessRunning {
            motion.animate { toggles.select(1, in: "mainSurface") }
            do { try await runner.send(line) } catch { processStatus = "Couldn't run \(line) in the terminal: \(error)" }
            return
        }
        if let executable = services.executable, terminals[id] == nil {
            terminals[id] = EmbeddedTerminalRunner(
                launcher: SupervisedTerminalLauncher(supervisor: services.supervisor, executable: executable),
                lock: services.locks, attentionCenter: terminalCenter)
        }
        terminals[id]?.launchArguments = { [weak self] in self?.launchArguments(for: $0) ?? [] }
        terminals[id]?.initialPrompt = line
        await openInTerminal()
    }

    private func ensureRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        let cwd: URL
        let launch: SessionLaunch
        if let rt = runtimes[id], let next = rt.runner.nextLaunch {
            cwd = rt.cwd
            // The terminal may have created the JSONL since: then it's always a resume.
            launch = jsonlExists(id) ? .resume(id) : next
        } else if let fresh = newSessions[id] {
            cwd = fresh
            launch = jsonlExists(id) ? .resume(id) : .new(id)
        } else {
            guard let path = try store.session(id)?.cwd else { throw LaunchError.unknownCwd }
            cwd = URL(fileURLWithPath: path)
            launch = .resume(id)
        }
        let runner = runtimes[id]?.runner ?? HeadlessRunner(
            launcher: SupervisedHeadlessLauncher(supervisor: services.supervisor, executable: executable),
            lock: services.locks)
        runner.launchArguments = { [weak self] in self?.launchArguments(for: $0) ?? [] }
        let rt = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: cwd, runner: runner)
        rt.onInit = { [weak self] info in self?.commands.learn(from: info) }
        rt.onResult = { [weak self] result in self?.learnContextWindows(result.contextWindows) }
        rt.onSyntheticText = { [weak self] text in self?.syntheticText(text) }
        runtimes[id] = rt
        try await services.pool.start(runner, launch, cwd: cwd)
        return rt
    }

    private func jsonlExists(_ id: SessionID) -> Bool {
        if (try? store.session(id)) != nil { return true }
        guard let cwd = newSessions[id] else { return false }
        return FileManager.default.fileExists(atPath: Self.transcriptURL(projects: paths.claudeProjects, cwd: cwd, id: id).path)
    }

    private func cwd(of id: SessionID) -> URL? {
        if let c = newSessions[id] { return c }
        if let c = runtimes[id]?.cwd { return c }
        return (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
    }

    // MARK: Terminal Strategy (ADR 0027: the backup; switching happens between turns)

    /// Terminal Runners by Session. Each owns its terminal view, so scrollback survives toggling.
    private(set) var terminals: [SessionID: EmbeddedTerminalRunner] = [:]
    /// The Session whose terminal is starting (the launching state).
    private(set) var launchingTerminal: SessionID?
    /// Hook-based "needs you" for terminal Sessions (ADR 0029). Nil until first use; `hooksUnavailable` says
    /// why when the socket couldn't be bound (for example a second app instance).
    @ObservationIgnored private var _terminalCenter: TerminalAttentionCenter?
    private(set) var hooksUnavailable: String?
    var terminalCenter: TerminalAttentionCenter {
        if let c = _terminalCenter { return c }
        let c: TerminalAttentionCenter
        do {
            c = try TerminalAttentionCenter(listener: HookListener(socketURL: HookListener.defaultSocketURL))
        } catch {
            hooksUnavailable = "\"Needs you\" isn't available for terminal Sessions: \(error)"
            c = TerminalAttentionCenter()
        }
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
        guard let id = selectedSessionID, let cwd = cwd(of: id) else { return }
        if let rt = runtimes[id], rt.isTurnActive {
            processStatus = "Couldn't switch: a turn is running. Stop it or wait for it to finish."
            return
        }
        guard let executable = services.executable else { processStatus = "Couldn't start claude: \(LaunchError.claudeNotFound)"; return }
        motion.animate { toggles.select(1, in: "mainSurface") }
        if terminals[id]?.isProcessRunning == true { return }
        launchingTerminal = id
        defer { launchingTerminal = nil }
        if let rt = runtimes[id], rt.runner.isProcessRunning {
            await rt.runner.shutdown()
            services.pool.remove(id)
        }
        let runner = terminals[id] ?? EmbeddedTerminalRunner(
            launcher: SupervisedTerminalLauncher(supervisor: services.supervisor, executable: executable),
            lock: services.locks, attentionCenter: terminalCenter)
        runner.launchArguments = { [weak self] in self?.launchArguments(for: $0) ?? [] }
        terminals[id] = runner
        let launch: SessionLaunch = jsonlExists(id) ? .resume(id) : (runner.nextLaunch ?? .new(id))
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

    /// The Session's Attention state from every signal: headless requests and turns, terminal hooks, and
    /// JSONL / registry activity for Sessions running elsewhere.
    func attention(of id: SessionID) -> AttentionState {
        let rt = runtimes[id]
        let hooks = _terminalCenter?.state(of: id) ?? .idle
        if rt?.pendingRequests.isEmpty == false || hooks == .needsYou { return .needsYou }
        if rt?.isTurnActive == true || hooks == .working || activity.isWorking(id) { return .working }
        let done = rt?.unreviewed == true || hooks == .doneUnreviewed || activity.finished.contains(id)
        // What the user is looking at in the key window counts as reviewed.
        if done, !(id == selectedSessionID && NSApp?.isActive == true) { return .doneUnreviewed }
        return .idle
    }

    /// Sessions that may have a non-idle state (everything else is idle by construction).
    var attentionCandidates: Set<SessionID> {
        Set(runtimes.keys).union(_terminalCenter?.attention.keys.map { $0 } ?? []).union(activity.live.keys)
            .union(activity.lastWrite.keys).union(activity.finished)
    }

    var needsYou: [SessionID] { attentionCandidates.filter { attention(of: $0) == .needsYou }.sorted { $0.rawValue < $1.rawValue } }

    /// Sessions needing you outside the current Workspace (shown on the switcher).
    var needsYouElsewhere: Int {
        let here = Set(sidebar.sections.flatMap { $0.sessions.map(\.sessionID) })
        return needsYou.filter { !here.contains($0) }.count
    }

    /// Jumps to the next Session that needs you (⌘J), in sidebar order, wrapping around.
    func selectNextNeedsYou() {
        let order = sidebar.sections.flatMap { ordered($0.sessions) }.map(\.sessionID) + ordered(unsorted).map(\.sessionID)
        let needing = Set(needsYou)
        guard !needing.isEmpty else { return }
        let ordered = order.filter(needing.contains) + needing.filter { !order.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        let start = selectedSessionID.flatMap { ordered.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        select(ordered[start % ordered.count])
    }

    // MARK: Stable ordering

    /// Positions are frozen once seen: nothing reorders while you look. A Session moves only when its
    /// Attention state group changes, or when you re-sort on request.
    @ObservationIgnored private var frozenOrder: [String: Int] = [:]
    @ObservationIgnored private var nextTop = 0
    private(set) var sortGeneration = 0

    func ordered(_ sessions: [SessionSummary]) -> [SessionSummary] {
        for s in sessions where frozenOrder[s.id] == nil {
            // First sight: newest activity first (the query order); later arrivals go on top.
            nextTop -= 1
            frozenOrder[s.id] = frozenOrder.isEmpty ? 0 : nextTop
        }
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
        nextTop = 0
        var i = 0
        for s in sidebar.sections.flatMap(\.sessions) + unsorted { frozenOrder[s.id] = i; i += 1 }
        sortGeneration += 1
    }

    // MARK: Badge and notification (needs you only)

    @ObservationIgnored private var notified: Set<SessionID> = []
    @ObservationIgnored private var attentionTimer: Timer?

    func startAttentionSignals() {
        attentionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAttentionSignals() }
        }
    }

    func updateAttentionSignals() {
        let needing = Set(needsYou)
        NSApp?.dockTile.badgeLabel = needing.isEmpty ? nil : "\(needing.count)"
        let fresh = needing.subtracting(notified)
        notified = needing
        // Notify only when the user isn't already looking at that Session.
        for id in fresh where !(NSApp?.isActive == true && id == selectedSessionID) { notify(id) }
    }

    private func notify(_ id: SessionID) {
        guard Bundle.main.bundleIdentifier != nil else { return }  // unit tests run without an app bundle
        let center = UNUserNotificationCenter.current()
        let title = (try? store.session(id))?.flatMap { $0.title ?? $0.firstPrompt } ?? "A Session"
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

    func dismissCatchUp() {
        if let card = catchUp, let id = selectedSessionID { markSeen(id, upTo: card.endOffset) }
        motion.animate { catchUp = nil }
    }

    public func switchWorkspace(_ id: Int64) {
        // The sidebar snapshot arrives asynchronously, so the Workspace being left is the last one asked for.
        if let old = requestedWorkspaceID ?? currentWorkspaceID, old != id { offerToStopIdle(leaving: old) }
        requestedWorkspaceID = id
        workspaceRecency[String(id)] = Date()
        defaults.set(workspaceRecency, forKey: "workspaceRecency")
        defaults.set(id, forKey: "selectedWorkspaceId")
        observeSidebar(workspaceId: id)
    }

    @discardableResult
    public func createWorkspace(name: String, repos: [String]) throws -> WorkspaceRecord {
        let ws = try store.createWorkspace(name: name, repos: repos)
        switchWorkspace(ws.id!)
        return ws
    }

    public func updateWorkspace(_ id: Int64, name: String, repos: [String]) throws {
        try store.renameWorkspace(id, to: name)
        let current = Set(try store.repos(of: id))
        let wanted = Set(repos.map(PathNormalizer.normalize))
        for removed in current.subtracting(wanted) { try store.removeRepo(removed, from: id) }
        for added in wanted.subtracting(current) { try store.addRepo(added, to: id) }
    }

    public func deleteWorkspace(_ id: Int64) throws {
        try store.deleteWorkspace(id)
        if currentWorkspaceID == id { observeSidebar(workspaceId: nil) }
        if requestedWorkspaceID == id { requestedWorkspaceID = nil }
    }

    public func moveSession(_ id: SessionID, toSection section: Int64) {
        try? store.moveSession(id, toSection: section)
    }

    public func resetAssignment(_ id: SessionID) {
        try? store.resetAssignment(id)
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
                               symbol: ws.id == sidebar.workspaceId ? "checkmark" : "square.stack.3d.up",
                               keywords: repos.joined(separator: " "))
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
        await services.pool.shutdownAll()
    }
}

/// Holds quitting until running `claude` processes are stopped, at most `limit` (process-lifecycle.md,
/// "Shutdown"). Anything still alive after that is found by the reaper on the next launch.
@MainActor
public final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    public static let limit: Duration = .seconds(4)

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
        (UserDefaults.standard.dictionary(forKey: "contextWindows") as? [String: Int]) ?? [:]
    }

    func learnContextWindows(_ windows: [String: Int]) {
        guard !windows.isEmpty else { return }
        var all = learnedContextWindows
        for (model, window) in windows where window > 0 { all[model] = window }
        UserDefaults.standard.set(all, forKey: "contextWindows")
        contextWindowsVersion += 1
    }

    /// The selected Session's context use, from the index (last usage, model) and the open transcript's
    /// compaction rows. Nil before the first reply.
    var contextUsage: ContextUsage? {
        _ = contextWindowsVersion
        guard let record = selectedSession, let json = record.lastUsageJSON,
              let usage = try? JSONDecoder().decode(Usage.self, from: Data(json.utf8)) else { return nil }
        let (window, assumed) = ContextWindows.window(for: record.model, learned: learnedContextWindows)
        let compactions = transcript?.rows.compactMap { row -> Int? in
            if case .compaction(_, _, let pre) = row { return pre } else { return nil }
        } ?? []
        return ContextUsage(tokens: ContextUsage.tokens(of: usage), window: window, windowIsAssumed: assumed,
                            compactions: compactions)
    }
}

// MARK: Changes (the diff view, M2 step 25)

extension AppModel {
    static let changesSurface = 2

    var showsChanges: Bool { toggles.selected("mainSurface") == Self.changesSurface }

    /// Shows the Session's changed files on the main surface, scrolled to `path` if given. Read-only.
    func showChanges(focus path: String? = nil) {
        changesFocus = path
        motion.animate { toggles.select(Self.changesSurface, in: "mainSurface") }
        Task { await loadChanges() }
    }

    /// Back to the transcript (or the terminal, if its process is running).
    func closeChanges() {
        let terminalRunning = selectedSessionID.flatMap { terminals[$0]?.isProcessRunning } == true
        motion.animate { toggles.select(terminalRunning ? 1 : 0, in: "mainSurface") }
    }

    /// Reads the changes off the main actor; re-run when the transcript grows while they're shown.
    func loadChanges() async {
        guard let id = selectedSessionID, let url = selectedSession?.url ?? transcript?.fileURL else { changes = []; return }
        let found = await Task.detached(priority: .userInitiated) {
            (try? FileChanges.read(TranscriptFileReader(fileURL: url))) ?? []
        }.value
        guard selectedSessionID == id else { return }
        changes = found
    }
}

// MARK: Breadcrumb (M2 step 27)

enum BreadcrumbSegment: String, Identifiable {
    case workspace, section, session
    var id: String { rawValue }
}

extension AppModel {
    /// The Section holding the selected Session (nil for Unsorted or a new Session).
    var selectedSection: SidebarSnapshot.Section? {
        guard let selected = selectedSessionID else { return nil }
        // An automated run sits in no Section; the jump bar shows its parent's (ADR 0036).
        let id = selectedRunParent ?? selected
        return sidebar.sections.first { $0.sessions.contains { $0.sessionID == id } }
    }

    /// Opens a breadcrumb segment's Picker (⌃1, ⌃2, ⌃3).
    func openBreadcrumb(_ segment: BreadcrumbSegment) {
        if segment == .workspace { showWorkspaceSwitcher = true } else { breadcrumbPicker = segment }
    }

    /// Sections of the current Workspace; choosing one opens its most recent Session.
    func sectionPickerEntries() -> [PickerEntry] {
        sidebar.sections.map { section in
            let needsYou = section.sessions.filter { attention(of: $0.sessionID) == .needsYou }.count
            return PickerEntry(id: String(section.id), title: section.record.name,
                               subtitle: section.record.repoPath,
                               detail: needsYou > 0 ? "\(needsYou) need you" : "\(section.sessions.count)",
                               symbol: section.id == selectedSection?.id ? "checkmark" : "folder",
                               keywords: section.record.repoPath ?? "")
        }
    }

    func chooseSection(_ id: Int64) {
        guard let section = sidebar.sections.first(where: { $0.id == id }),
              let first = ordered(section.sessions).first else { return }
        select(first.sessionID)
    }

    /// Sessions of the selected Session's Section (or of Unsorted), in sidebar order.
    func sessionPickerEntries() -> [PickerEntry] {
        let sessions = selectedSection.map { ordered($0.sessions) } ?? ordered(unsorted)
        return sessions.map { s in
            PickerEntry(id: s.id, title: s.displayName,
                        subtitle: s.firstPrompt.map { String($0.prefix(120)) },
                        detail: [attention(of: s.sessionID).label, s.lastActivityAt.map { RelativeTime.short($0) }]
                            .compactMap { $0 }.joined(separator: " · "),
                        symbol: s.sessionID == selectedSessionID ? "checkmark" : "bubble.left",
                        keywords: s.firstPrompt ?? "")
        }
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
                               subtitle: hit.text.count > firstLine.count ? "\(hit.text.count) characters" : nil,
                               detail: [project, hit.timestamp.map { RelativeTime.short($0) }].compactMap { $0 }.joined(separator: " · "),
                               symbol: hit.text.hasPrefix("/") ? "command" : "text.bubble",
                               keywords: hit.text)
        }
    }

    /// Enter on a history row: open the Session it was typed in.
    func jumpToHistory(_ entry: PickerEntry) {
        guard let id = entry.id.split(separator: "#").first else { return }
        select(SessionID(String(id)))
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
            guard runner.currentState == .idle, (try? store.assignment(of: id))?.workspaceId == workspace else { return nil }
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
        for id in offer.sessions where services.pool.runner(for: id)?.currentState == .idle {
            await services.pool.runner(for: id)?.shutdown()
            services.pool.remove(id)
        }
    }

    func keepLeftBehind() { motion.animate { leftBehind = nil } }
}

// MARK: Per-Session MCP (M2 step 31)

extension AppModel {
    func mcpFolder(_ id: SessionID) -> URL? {
        newSessions[id] ?? runtimes[id]?.cwd ?? (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
    }

    /// Servers the CLI would load for this Session's folder (user, local and project scope).
    func mcpServers(for id: SessionID) -> [MCPServer] {
        guard let folder = mcpFolder(id) else { return [] }
        return MCPDiscovery.servers(claudeJSON: paths.claudeJSON, folder: folder)
    }

    func mcpSelection(for id: SessionID) -> MCPSelection {
        _ = mcpVersion
        guard let json = try? store.mcpSelectionJSON(id),
              let sel = try? JSONDecoder().decode(MCPSelection.self, from: Data(json.utf8)) else { return .all }
        return sel
    }

    /// The flags for the next spawn of this Session.
    func mcpArguments(for id: SessionID) -> [String] {
        let selection = mcpSelection(for: id)
        return selection == .all ? [] : selection.arguments(servers: mcpServers(for: id))
    }

    /// Whether a change waits for the next start (a process is running a turn, or a terminal is open).
    func mcpChangeIsPending(_ id: SessionID) -> Bool {
        runtimes[id]?.runner.isProcessRunning == true || terminals[id]?.isProcessRunning == true
    }

    /// Saves the choice. An idle headless process is stopped so the next turn starts with it; a busy one
    /// or an open terminal keeps running and picks it up on its next start.
    func setMCPSelection(_ selection: MCPSelection, for id: SessionID) async {
        let json = selection == .all ? nil : (try? JSONEncoder().encode(selection)).map { String(decoding: $0, as: UTF8.self) }
        try? store.setMCPSelectionJSON(json, for: id)
        mcpVersion += 1
        if let rt = runtimes[id], rt.runner.isProcessRunning, rt.runner.currentState == .idle {
            await rt.runner.shutdown()
            services.pool.remove(id)
        }
    }
}

// MARK: Native built-ins (M2 step 32)

enum NativeReport: Identifiable {
    case context(JSONValue)
    case usage(String)
    var id: String { switch self { case .context: "context"; case .usage: "usage" } }
}

extension AppModel {
    /// What `/model` offers (the CLI's own list, cli-facts). A full model ID can be typed as `/model <id>`.
    static let modelChoices: [(name: String, summary: String)] = [
        ("default", "The account's default model"), ("best", "The most capable model available"),
        ("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku"), ("fable", "Fable"),
        ("sonnet[1m]", "Sonnet, 1M context"), ("opus[1m]", "Opus, 1M context"), ("fable[1m]", "Fable, 1M context"),
        ("opusplan", "Opus for planning, Sonnet otherwise"),
    ]

    /// The model chosen for a Session with `/model`, kept across restarts (the CLI's `set_model` only lasts
    /// for the running process).
    func sessionModel(_ id: SessionID) -> String? {
        (UserDefaults.standard.dictionary(forKey: "sessionModels") as? [String: String])?[id.rawValue]
    }

    /// Flags for each spawn: the Session's model, then its MCP choice.
    func launchArguments(for id: SessionID) -> [String] {
        let model = sessionModel(id).map { ["--model", $0] } ?? []
        return model + mcpArguments(for: id)
    }

    func switchModel(to name: String) async {
        guard let id = selectedSessionID else { return }
        var all = (UserDefaults.standard.dictionary(forKey: "sessionModels") as? [String: String]) ?? [:]
        all[id.rawValue] = name == "default" ? nil : name
        UserDefaults.standard.set(all, forKey: "sessionModels")
        // A running process switches now; otherwise `--model` applies when it starts.
        guard let rt = runtimes[id], rt.runner.isProcessRunning else { return }
        do { try await rt.runner.setModel(name) } catch { processStatus = "Couldn't switch the model: \(error)" }
    }

    /// `/context`: the CLI's own breakdown (`get_context_usage`). Starts the Session's process if needed.
    func showContextReport() async {
        guard let id = selectedSessionID else { return }
        do {
            let rt = try await ensureRuntime(id)
            let report = try await rt.runner.contextUsage()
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
        nativeReport = .usage(text)
    }
}
