import AppCore
import Darwin
import Foundation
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

    public static var standard: AppPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName)
        return AppPaths(claudeProjects: home.appending(path: ".claude/projects"), support: support)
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

    public private(set) var sidebar = SidebarSnapshot()
    /// Only filled while the Unsorted group is expanded (memory follows what's visible).
    public private(set) var unsorted: [SessionSummary] = []
    public var unsortedExpanded = false { didSet { observeUnsorted() } }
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
    /// Process services, created on first use: launching and browsing spawn nothing (principle 1).
    @ObservationIgnored private var _services: RunnerServices?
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
        let saved = defaults.object(forKey: "selectedWorkspaceId") as? Int64
        observeSidebar(workspaceId: saved)
        layouts.startWatching()
        let indexer = indexer
        let store = store
        activity.start()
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
        Task { processStatus = await services.reapAndAudit() }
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
            MainActor.assumeIsolated { self?.sidebar = snapshot }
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
        transcript?.stopWatching()
        transcript = nil
        catchUp = nil
        observeSelection()
        guard let id else { return }
        guard let record = try? store.session(id) else {
            if let cwd = newSessions[id] {  // a new Session: its JSONL appears with the first prompt
                let t = TranscriptModel(sessionID: id, fileURL: Self.transcriptURL(projects: paths.claudeProjects, cwd: cwd, id: id))
                transcript = t
            }
            return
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

    private func ensureRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        let cwd: URL
        let launch: SessionLaunch
        if let rt = runtimes[id], let next = rt.runner.nextLaunch {
            cwd = rt.cwd
            launch = next
        } else if let fresh = newSessions[id] {
            cwd = fresh
            launch = .new(id)
        } else {
            guard let path = try store.session(id)?.cwd else { throw LaunchError.unknownCwd }
            cwd = URL(fileURLWithPath: path)
            launch = .resume(id)
        }
        let runner = runtimes[id]?.runner ?? HeadlessRunner(
            launcher: SupervisedHeadlessLauncher(supervisor: services.supervisor, executable: executable),
            lock: services.locks)
        let rt = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: cwd, runner: runner)
        runtimes[id] = rt
        try await services.pool.start(runner, launch, cwd: cwd)
        return rt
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
    }

    public func moveSession(_ id: SessionID, toSection section: Int64) {
        try? store.moveSession(id, toSection: section)
    }

    public func resetAssignment(_ id: SessionID) {
        try? store.resetAssignment(id)
    }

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
