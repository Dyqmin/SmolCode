import AppCore
import AppKit
import Foundation
import GRDB
import Layouts
import Observation
import Runners
import SessionIndex

/// The sidebar: which Workspace it shows, that Workspace's Sections and Sessions as the index has them, what's collapsed, and every change to
/// Workspaces and Sections. Also the offer to stop what still runs in the Workspace just left.
@MainActor @Observable
final class WorkspaceStore {
    private(set) var sidebar = SidebarSnapshot()

    /// Sidebar Sections the user collapsed (expanded is the default). In the app's defaults.
    private(set) var sectionsCollapsed: Set<Int64>
    /// Fork families the user collapsed in the sidebar (expanded is the default, ADR 0039).
    private(set) var forksCollapsed: Set<SessionID> = []
    /// Dragging a Section to another place in the sidebar (ADR 0209).
    @ObservationIgnored let sectionReorder: SectionReorder
    /// Where the pointer was, and when, at the last click that showed or hid sidebar rows (`rowsJustToggled`).
    @ObservationIgnored private var rowToggle: (pointer: NSPoint, at: Date)?

    /// The Workspace menu's popover (⇧⌘O).
    var showSwitcher = false
    /// The Workspace editor sheet (create or edit), opened from the menu or the sidebar.
    var editor: WorkspaceEditor.Mode?
    /// The Manage Workspaces sheet (ADR 0208).
    var showManager = false
    /// Idle processes of the Workspace just left, offered for stopping (M2 step 30). Nothing stops without the user's yes.
    private(set) var leftBehind: LeftBehind?

    /// When each Workspace was last switched to (Picker ranking).
    @ObservationIgnored private(set) var recency: [String: Date]
    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let motion: MotionSettings
    /// The Sessions' processes; nil while none was ever started.
    @ObservationIgnored private let pool: () -> RunnerPool?
    /// Runs right after `sidebar` is replaced, in the same turn of the main thread.
    @ObservationIgnored private let sidebarChanged: (SidebarSnapshot) -> Void
    @ObservationIgnored private let readFailed: (any Error) -> Void

    init(store: SessionIndexStore, defaults: UserDefaults, motion: MotionSettings, pool: @escaping () -> RunnerPool?,
         sidebarChanged: @escaping (SidebarSnapshot) -> Void, readFailed: @escaping (any Error) -> Void) {
        self.store = store
        self.defaults = defaults
        self.motion = motion
        self.pool = pool
        self.sidebarChanged = sidebarChanged
        self.readFailed = readFailed
        sectionReorder = SectionReorder(motion: motion)
        recency = defaults.dictionary(forKey: "workspaceRecency") as? [String: Date] ?? [:]
        sectionsCollapsed = Set((defaults.array(forKey: "sectionsCollapsed") as? [Int64]) ?? [])
    }

    var currentID: Int64? { sidebar.workspaceId }
    var current: WorkspaceRecord? { sidebar.workspaces.first { $0.id == sidebar.workspaceId } }

    // MARK: Observation

    /// Shows the Workspace shown last, at launch.
    func start() { observe(defaults.object(forKey: "selectedWorkspaceId") as? Int64) }

    /// The first snapshot is read at once (`.immediate`, ADR 0167), so the window's first frame and a Workspace switch show
    /// the right sidebar: read asynchronously, it came a frame later, after the no-Workspace hint, and the sidebar was
    /// built twice. Later changes arrive asynchronously.
    private func observe(_ workspace: Int64?) {
        let sidebars = ValueObservation.tracking { db in try SessionIndexStore.sidebar(db, workspaceId: workspace) }
            .removeDuplicates()
        observation = sidebars.start(in: store.db, scheduling: .immediate) { [weak self] error in
            self?.readFailed(error)
        } onChange: { [weak self] snapshot in
            guard let self else { return }
            sidebar = snapshot
            sidebarChanged(snapshot)
        }
    }

    // MARK: Workspaces

    func switchTo(_ id: Int64) {
        let old = currentID
        recency[String(id)] = Date()
        defaults.set(recency, forKey: "workspaceRecency")
        defaults.set(id, forKey: "selectedWorkspaceId")
        observe(id)
        // Against the Workspace now shown: an id that no longer exists shows the first one, a failed read the old one.
        if let old, old != currentID { offerToStopIdle(leaving: old) }
    }

    /// ⌃1…⌃9: the Workspace at that position.
    func switchTo(index: Int) {
        guard sidebar.workspaces.indices.contains(index), let id = sidebar.workspaces[index].id else { return }
        switchTo(id)
    }

    @discardableResult
    func create(name: String, repos: [String], accounts: [Int64] = [], membership: MembershipRule = .chosen) throws -> WorkspaceRecord {
        var ws = try store.createWorkspace(name: name, repos: repos)
        if membership != .chosen {
            try store.setMembership(membership, of: ws.id!)
            ws.membership = membership.id
        }
        for account in accounts { try store.setWorkspaceAccount(ws.id!, to: account) }
        switchTo(ws.id!)
        return ws
    }

    func update(_ id: Int64, name: String, repos: [String], accounts: [Int64] = [], membership: MembershipRule? = nil) throws {
        try store.renameWorkspace(id, to: name)
        if let membership { try store.setMembership(membership, of: id) }
        for account in accounts { try store.setWorkspaceAccount(id, to: account) }
        let current = Set(try store.repos(of: id))
        let wanted = Set(repos.map(PathNormalizer.normalize))
        for removed in current.subtracting(wanted) { try store.removeRepo(removed, from: id) }
        for added in wanted.subtracting(current) { try store.addRepo(added, to: id) }
    }

    func delete(_ id: Int64) throws {
        try store.deleteWorkspace(id)
        if currentID == id { observe(nil) }
    }

    /// Closes the Workspace menu if it's open. True if it closed it (Esc layering: the composer's Esc must not stop
    /// a turn while a popover is in front).
    func closeSwitcher() -> Bool {
        guard showSwitcher else { return false }
        showSwitcher = false
        return true
    }

    /// Entries for the Workspace switcher (the first Picker use).
    func pickerEntries() -> [PickerEntry] {
        sidebar.workspaces.map { ws in
            let repos = (try? store.repos(of: ws.id!)) ?? []
            return PickerEntry(id: String(ws.id!), title: ws.name,
                               subtitle: repos.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "),
                               detail: "\(sidebar.sessionCounts[ws.id!] ?? 0)",
                               symbol: "square.stack.3d.up",
                               keywords: repos.joined(separator: " "), chosen: ws.id == sidebar.workspaceId)
        } + [PickerEntry(id: "new", title: "New Workspace…", symbol: "plus")]
    }

    /// "3 folders · 12 Sessions" for the Workspace menu, then its Accounts' names unless they're the Default ones (ADR 0109).
    func summary(of ws: WorkspaceRecord, accounts names: String) -> String {
        let folders = ws.id.flatMap { sidebar.folderCounts[$0] } ?? 0
        let sessions = ws.id.flatMap { sidebar.sessionCounts[$0] } ?? 0
        let suffix = names.isEmpty ? "" : " · " + names
        if folders == 0 && sessions == 0 { return "No folders yet" + suffix }
        return "\(folders) folder\(folders == 1 ? "" : "s") · \(sessions) Session\(sessions == 1 ? "" : "s")" + suffix
    }

    /// The position of a Workspace in the menu (its ⌃ number − 1, and its tile color).
    func index(of id: Int64?) -> Int {
        sidebar.workspaces.firstIndex { $0.id == id } ?? 0
    }

    // MARK: Sections and their Sessions

    func moveSession(_ id: SessionID, toSection section: Int64) {
        try? store.moveSession(id, toSection: section)
    }

    /// Sessions dropped on a Section (drag and drop in the sidebar): manual moves.
    func drop(_ ids: [String], onto section: Int64) -> Bool {
        for id in ids { moveSession(SessionID(id), toSection: section) }
        return !ids.isEmpty
    }

    /// Takes a Session out of the current Workspace (it goes back to Unsorted, ADR 0047, 0049).
    func removeSession(_ id: SessionID) {
        guard let ws = currentID else { return }
        try? store.removeSession(id, fromWorkspace: ws)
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

    func createSection(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let ws = currentID else { return }
        _ = try? store.createSection(named: trimmed, in: ws)
    }

    func renameSection(_ id: Int64, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        try? store.renameSection(id, to: trimmed)
    }

    func deleteSection(_ id: Int64) { try? store.deleteSection(id) }

    // MARK: What the sidebar shows

    func setSectionExpanded(_ section: Int64, _ expanded: Bool) {
        if expanded { sectionsCollapsed.remove(section) } else { sectionsCollapsed.insert(section) }
        defaults.set(Array(sectionsCollapsed), forKey: "sectionsCollapsed")
    }

    func setForksExpanded(_ original: SessionID, _ expanded: Bool) {
        if expanded { forksCollapsed.remove(original) } else { forksCollapsed.insert(original) }
    }

    /// A collapsed family opens while one of its forks is selected. The selection is read only for a collapsed one, so a row of any other
    /// doesn't observe it.
    func forksExpanded(_ family: SessionFamily, selected: @autoclosure () -> SessionID?) -> Bool {
        !forksCollapsed.contains(family.session.sessionID) || family.members.contains { $0.sessionID == selected() }
    }

    /// The Sections in the order the sidebar shows: while one is dragged, with it where it would land.
    var shownSections: [SidebarSnapshot.Section] {
        guard sectionReorder.isActive else { return sidebar.sections }
        let shown = sectionReorder.order.compactMap { id in sidebar.sections.first { $0.id == id } }
        return shown.count == sidebar.sections.count ? shown : sidebar.sections
    }

    /// Not collapsed, nor folded while a Section is dragged.
    func showsRows(of section: Int64) -> Bool {
        !sectionsCollapsed.contains(section) && !sectionReorder.folded.contains(section)
    }

    /// Whether the Section above this one shows its rows.
    func followsOpenSection(_ id: Int64) -> Bool {
        let sections = shownSections
        guard let i = sections.firstIndex(where: { $0.id == id }), i > 0 else { return false }
        return showsRows(of: sections[i - 1].id)
    }

    /// Call before a click shows or hides sidebar rows.
    func noteRowToggle() { rowToggle = (NSEvent.mouseLocation, Date()) }

    /// Rows were just shown or hidden and the pointer hasn't moved since. After a second it no longer matters: rows
    /// that scroll under a still pointer are hovered.
    var rowsJustToggled: Bool {
        guard let rowToggle else { return false }
        return rowToggle.pointer == NSEvent.mouseLocation && Date().timeIntervalSince(rowToggle.at) < 1
    }

    // MARK: Leaving a Workspace (M2 step 30)

    /// Idle Runners (process alive, no turn in progress) whose Sessions belong to `workspace`.
    private func idleRunners(in workspace: Int64) -> [SessionID] {
        guard let pool = pool() else { return [] }
        return pool.runners.compactMap { id, runner in
            guard runner.currentState == .idle, !runner.hasRunningCommands, (try? store.assignment(of: id))?.workspaceId == workspace else { return nil }
            return id
        }.sorted { $0.rawValue < $1.rawValue }
    }

    private func offerToStopIdle(leaving workspace: Int64) {
        let idle = idleRunners(in: workspace)
        guard !idle.isEmpty else { leftBehind = nil; return }
        let name = (try? store.workspaces())?.first { $0.id == workspace }?.name ?? "the last Workspace"
        motion.animate { leftBehind = LeftBehind(workspaceName: name, sessions: idle) }
    }

    /// The user said yes: shut those Runners down (only ones still idle; a turn may have started since).
    func stopLeftBehind() async {
        guard let offer = leftBehind, let pool = pool() else { return }
        motion.animate { leftBehind = nil }
        for id in offer.sessions {
            guard let runner = pool.runner(for: id), runner.currentState == .idle, !runner.hasRunningCommands else { continue }
            await runner.shutdown()
            pool.remove(id)
        }
    }

    func keepLeftBehind() { motion.animate { leftBehind = nil } }
}

struct LeftBehind: Equatable {
    var workspaceName: String
    var sessions: [SessionID]
}
