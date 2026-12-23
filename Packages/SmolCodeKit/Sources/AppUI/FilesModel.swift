import AppKit
import Files
import Foundation
import Git
import Highlighting
import ReadModel

/// The state of the side pane's Files tab or of its Changes tab, an object each (ADRs 0112, 0145, 0196): the open files,
/// the list beside the viewer (the folder's tree; or the Session's or git's changes), and the shown file's diff in
/// Changes. It holds data only while its tab exists (`attach`); `detach` stops watching and lets the listing, git's
/// changes and the open files go, keeping just which files were open per folder.
@MainActor @Observable
final class FilesModel {
    /// Which pane tab it's for.
    enum Kind: Sendable { case files, changes }

    /// What a list shows, and what a file opened from it does (ADR 0145). Paths elsewhere in the model are relative to the folder,
    /// or absolute for a file outside it (the Session can edit those).
    enum Mode: String, CaseIterable, Sendable {
        /// The folder's tree; files show as they are.
        case files
        /// The files the Session edited; a shown file has its edits marked.
        case session
        /// What differs from git's `HEAD`; a shown file has its diff marked.
        case git
    }

    /// A changed file in the Session or Git list.
    struct ChangeRow: Equatable, Sendable {
        enum Kind: Sendable { case modified, added, deleted, untracked }
        var path: String
        var kind: Kind
        /// Lines added and removed; nil when not known (a binary file, an untracked one not counted yet).
        var added: Int? = nil
        var removed: Int? = nil
    }

    /// Git's changes for the folder, or why there are none.
    enum GitState: Equatable {
        case idle, loading, notRepository
        case failed(String)
        case loaded(tracked: [ChangeRow], untracked: [String])
    }

    /// A tab: a file, and what it shows of it (ADR 0145): the file as it is (`.files`, opened from the tree), or its
    /// diff against the Session's edits or `HEAD` (opened from that list). A file can have both.
    struct TabID: Hashable, Sendable {
        var path: String
        var mode = Mode.files
    }

    /// An open file in a tab. `content` is nil while it loads; `spans` nil until highlighted.
    struct OpenFile: Identifiable, Equatable {
        var path: String
        /// The list it was opened from, which decides what it shows (`TabID`).
        var mode = Mode.files
        /// Lines (0-based) shown from folds of the diff (ADR 0145).
        var expanded = IndexSet()
        var content: FileContent?
        var spans: PackedSpans?
        var modified: Date?
        /// Bumped on every (re)load, so views can tell a new text from the same one; 0 until first loaded.
        var version = 0
        /// Its first load has started (it was selected).
        var requested = false
        var id: TabID { TabID(path: path, mode: mode) }
        var isDiff: Bool { mode != .files }
    }

    /// At most this many tabs; opening another closes the oldest.
    static let maxTabs = 8

    let kind: Kind

    init(kind: Kind = .files) {
        self.kind = kind
        mode = kind == .files ? .files : .session
    }

    /// Whether its pane tab is the one showing. While Changes is hidden it runs no git and reads no file again: it
    /// catches up when it shows.
    @ObservationIgnored var showing = true {
        didSet { if showing, !oldValue { catchUp() } }
    }
    /// Something changed while Changes was hidden.
    @ObservationIgnored fileprivate var stale = false

    private(set) var folder: URL?
    private(set) var listing: FileListing?
    private(set) var tree: FileTree?
    /// Bumped when the listing's files change (the tree reloads).
    private(set) var generation = 0
    /// Bumped when only git's marks change (the tree redraws its rows).
    private(set) var marksGeneration = 0
    private(set) var loading = false
    /// The list beside the viewer: always the tree in Files; in Changes the Session's (the default) or git's, chosen per
    /// run. The open files keep what they show.
    var mode: Mode {
        didSet { if mode == .git, mode != oldValue { loadGit() } }
    }
    /// Diff tabs show the whole file, not just the changes with a few lines around them (ADR 0145); per run.
    var wholeFile = false
    private(set) var tabs: [OpenFile] = []
    private(set) var selected: TabID?
    /// Expanded folders (relative paths), kept across re-lists.
    var expanded: Set<String> = []
    /// A line to scroll to in a tab (a code comment's chip, a change); a new token scrolls again. Only that tab
    /// scrolls, not the file's other one.
    private(set) var reveal: (tab: TabID, line: Int, token: Int)?
    /// The Session's changed files as given (`setSessionChanges`; nil until read), and as the Session list's rows.
    @ObservationIgnored fileprivate(set) var sessionChanges: [FileChange]?
    fileprivate(set) var sessionRows: [ChangeRow] = []
    /// Git's changes, listed while the Git list shows.
    fileprivate(set) var git = GitState.idle
    /// The git run in flight, and whether another was asked for meanwhile.
    @ObservationIgnored fileprivate var gitRun: UUID?
    @ObservationIgnored fileprivate var gitAgain = false
    /// A listing in flight, and whether the folder changed again meanwhile (one more runs after it).
    @ObservationIgnored private var listingRun: UUID?
    @ObservationIgnored private var listingAgain = false
    /// Bumped after each git run, changed or not.
    fileprivate(set) var gitRefreshes = 0
    /// Untracked files' line counts (nil: binary or too large), and the dates they were counted at.
    fileprivate(set) var lineCounts: [String: Int?] = [:]
    @ObservationIgnored fileprivate var countDates: [String: Date?] = [:]
    /// Bumped when line counts come in (the list's rows on screen show them).
    fileprivate(set) var countsGeneration = 0
    /// The Git list's untracked files are shown (their row is open).
    var untrackedExpanded = false
    @ObservationIgnored fileprivate var countQueue: Set<String> = []
    @ObservationIgnored fileprivate var countWanted: Set<String> = []
    /// Bumped when the Session's or git's changes change: the shown file's diff is worked out again.
    @ObservationIgnored fileprivate var sourceGeneration = 0
    /// The shown tab's diff, and its file's lines.
    fileprivate(set) var shownDiff: (id: TabID, changes: LineChanges, lineCount: Int)?
    @ObservationIgnored fileprivate var diffKey: DiffKey?
    @ObservationIgnored fileprivate var diffTask: Task<Void, Never>?
    /// The shown file's visible lines (1-based), as the code view reports them, and the change last scrolled to:
    /// Previous / Next Change go from there.
    @ObservationIgnored var visibleLines: (path: String, lines: ClosedRange<Int>)?
    @ObservationIgnored fileprivate var lastChange: (path: String, line: Int)?
    /// A diff tab just opened: its first change is scrolled to once its diff is known.
    @ObservationIgnored fileprivate var revealOnDiff: TabID?
    /// A file to open when the panel attaches (asked for while it was closed); survives `detach`.
    @ObservationIgnored private var openOnAttach: (path: String, change: Bool)?

    @ObservationIgnored private var watcher: FolderWatcher?
    /// The last highlight started, in Files or Changes: the next one waits for it, so only one runs at a time.
    private static var lastHighlight: Task<Void, Never>?
    /// Open tabs, the selected one and expanded folders per folder, restored when its panel opens again.
    @ObservationIgnored private var saved: [URL: (tabs: [TabID], selected: TabID?, expanded: Set<String>)] = [:]

    // MARK: Lifecycle

    /// Shows `folder` (the selected Session's): lists it, watches it and reopens its files.
    func attach(_ folder: URL) {
        guard folder != self.folder else { return }
        detach()
        self.folder = folder
        let state = saved[folder]
        expanded = state?.expanded ?? []
        let watcher = FolderWatcher(folder: folder) { [weak self] urls in
            Task { @MainActor in self?.folderChanged(urls) }
        }
        watcher.start()
        self.watcher = watcher
        if kind == .files { Task { await reload() } }  // Changes shows no tree
        sessionRows = Self.rows(of: sessionChanges ?? [], in: folder)
        if mode == .git { loadGit() }
        for tab in state?.tabs ?? [] { open(tab.path, mode: tab.mode, select: false) }
        if let tab = state?.selected ?? tabs.last?.id { select(tab) }
        if let pending = openOnAttach {
            openOnAttach = nil
            if pending.change { openChange(pending.path) } else { open(pending.path) }
        }
    }

    /// Opens `path` (its tab shown already stays, a diff tab too); while the panel is closed, once it opens.
    func show(_ path: String) {
        if folder == nil { openOnAttach = (path, false) } else if selected?.path != path { open(path) }
    }

    /// Opens `path` and scrolls to `line` (1-based); a diff tab shown already shows it, unfolding the lines around it.
    func show(_ path: String, line: Int) {
        show(path)
        if let selected, selected.path == path, selected.mode != .files, let i = tabs.firstIndex(where: { $0.id == selected }) {
            tabs[i].expanded.insert(integersIn: max(0, line - 1 - LineFolds.context)..<(line + LineFolds.context))
        }
        let tab = selected?.path == path ? selected ?? TabID(path: path) : TabID(path: path)
        reveal = (tab, line, (reveal?.token ?? 0) + 1)
    }

    /// Stops watching and lets the folder's data go (the panel closed or the Session changed).
    func detach() {
        watcher?.stop()
        watcher = nil
        for task in highlights.values { task.cancel() }
        highlights = [:]
        if let folder { saved[folder] = (tabs.map(\.id), selected, expanded) }
        folder = nil
        stale = false
        listing = nil
        tree = nil
        tabs = []
        selected = nil
        expanded = []
        loading = false
        sessionRows = []
        git = .idle
        gitRun = nil
        gitAgain = false
        listingRun = nil
        listingAgain = false
        lineCounts = [:]
        countDates = [:]
        countQueue = []
        countWanted = []
        shownDiff = nil
        diffKey = nil
        diffTask?.cancel()
        visibleLines = nil
        lastChange = nil
        revealOnDiff = nil
    }

    /// Lists the folder again. One listing at a time: changes during a run ask for one more after it, so a burst
    /// of events (`npm ci`, a build) can't pile up listings, each a git run or a walk of the whole tree.
    func reload() async {
        guard let folder else { return }
        guard listingRun == nil else {
            listingAgain = true
            return
        }
        let run = UUID()
        listingRun = run
        loading = listing == nil
        let listing = await FileListing.load(folder)
        guard folder == self.folder, listingRun == run else { return }
        listingRun = nil
        defer {
            if listingAgain {
                listingAgain = false
                Task { await reload() }
            }
        }
        if listing != self.listing {
            if var kept = self.listing, kept.paths == listing.paths, kept.fromGit == listing.fromGit,
               kept.truncated == listing.truncated {
                // Only git's marks moved (a file was edited): keep the paths and the tree, which a rebuild would make
                // again row by row, every open folder expanded anew.
                kept.marks = listing.marks
                self.listing = kept
                marksGeneration += 1
            } else {
                self.listing = listing
                tree = FileTree(paths: listing.paths)
                generation += 1
            }
            folderMarks = Self.folderMarks(listing.marks)
        }
        loading = false
    }

    // MARK: Open files

    /// A file's URL: relative to the folder, or absolute (a file outside it the Session edited).
    func url(_ path: String) -> URL? {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder?.appending(path: path)
    }

    func mark(_ path: String) -> FileMark? { listing?.marks[path] }

    /// A folder's mark: modified when anything in it is, else added when something new is in it.
    func folderMark(_ path: String) -> FileMark? { folderMarks[path] }

    /// Folder marks, worked out once per listing.
    @ObservationIgnored private var folderMarks: [String: FileMark] = [:]

    private static func folderMarks(_ marks: [String: FileMark]) -> [String: FileMark] {
        var folders: [String: FileMark] = [:]
        for (path, mark) in marks {
            var folder = (path as NSString).deletingLastPathComponent
            while !folder.isEmpty {
                if folders[folder] != .modified { folders[folder] = mark == .modified ? .modified : (folders[folder] ?? .added) }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        return folders
    }

    var selectedFile: OpenFile? { tabs.first { $0.id == selected } }

    /// Opens `path` in a tab showing it as it is (`.files`) or as a diff (or selects that tab). A tab's file loads
    /// when it's first selected, so tabs restored with the folder cost nothing until they're looked at.
    func open(_ path: String, mode: Mode = .files, select: Bool = true) {
        let id = TabID(path: path, mode: mode)
        if select, revealOnDiff != id { revealOnDiff = nil }
        if !tabs.contains(where: { $0.id == id }) {
            if tabs.count >= Self.maxTabs, let oldest = tabs.first(where: { $0.id != selected }) { close(oldest.id) }
            tabs.append(OpenFile(path: path, mode: mode))
        }
        if select { self.select(id) }
    }

    func select(_ id: TabID) {
        defer { updateShownDiff() }
        // The tab left lets its text go but keeps its packed spans (memory: only the shown file's text is held);
        // it reads the text again when selected, and keeps the spans if the file didn't change.
        if let previous = selected, previous != id, let i = tabs.firstIndex(where: { $0.id == previous }) {
            dropText(i)
        }
        selected = id
        if id.mode == .git { loadGit() }  // a git diff tab needs git's list, as it is now
        if let i = tabs.firstIndex(where: { $0.id == id }), !tabs[i].requested {
            tabs[i].requested = true
            load(id)
        }
    }

    func close(_ id: TabID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if selected == id {
            selected = nil
            if !tabs.isEmpty { select(tabs[min(i, tabs.count - 1)].id) }
        }
    }

    /// The line in the middle of the view (1-based), of the shown file.
    var middleLine: Int? {
        guard let visibleLines, visibleLines.path == selected?.path else { return nil }
        return (visibleLines.lines.lowerBound + visibleLines.lines.upperBound) / 2
    }

    /// Shows folded lines (0-based) of a diff tab.
    func expand(_ id: TabID, _ lines: Range<Int>) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].expanded.insert(integersIn: lines)
    }

    /// Queued highlights per tab, cancelled when their tab is left.
    @ObservationIgnored private var highlights: [TabID: Task<PackedSpans, Never>] = [:]

    private func dropText(_ i: Int) {
        highlights.removeValue(forKey: tabs[i].id)?.cancel()
        tabs[i].content = nil
        tabs[i].requested = false
        tabs[i].version += 1
    }

    /// Reads the file off the main thread, shows it, then highlights it (unless it kept spans for this version, or
    /// the file's other tab has them).
    private func load(_ id: TabID) {
        let path = id.path
        guard let url = url(path) else { return }
        Task { [weak self] in
            let (content, modified) = await Task.detached(priority: .userInitiated) {
                (FileContent.read(url), FileContent.modified(url))
            }.value
            guard let self, let i = self.tabs.firstIndex(where: { $0.id == id }), self.url(path) == url,
                  self.tabs[i].requested else { return }
            var keep = self.tabs[i].spans != nil && modified != nil && modified == self.tabs[i].modified
            if !keep, modified != nil,
               let other = self.tabs.first(where: { $0.path == path && $0.id != id && $0.spans != nil && $0.modified == modified }) {
                self.tabs[i].spans = other.spans
                keep = true
            }
            self.tabs[i].content = content
            self.tabs[i].modified = modified
            if !keep { self.tabs[i].spans = nil }
            self.tabs[i].version += 1
            let version = self.tabs[i].version
            if id == self.selected { self.updateShownDiff() }
            guard !keep, case .text(let text) = content, let language = CodeLanguage(path: path) else { return }
            let previous = Self.lastHighlight
            let work = Task.detached(priority: .utility) { () -> PackedSpans in
                await previous?.value
                guard !Task.isCancelled else { return PackedSpans() }  // the tab was left before its turn
                return Highlighter.shared.packedSpans(for: text, language: language)
            }
            self.highlights[id] = work
            Self.lastHighlight = Task { _ = await work.value }
            let spans = await work.value
            guard let j = self.tabs.firstIndex(where: { $0.id == id }), self.tabs[j].version == version else { return }
            self.tabs[j].spans = spans
        }
    }

    // MARK: Changes on disk

    /// Folders whose changes the panel ignores: what a walk skips, except `.git` (a commit or stage moves the marks).
    static let ignoredChangeFolders = FileListing.skippedFolders.subtracting([".git"])

    /// Every changed URL lies inside an ignored folder (at any depth under `folder`).
    static func onlyInSkippedFolders(_ urls: [URL], of folder: URL) -> Bool {
        let root = folder.standardizedFileURL.pathComponents.count
        return !urls.isEmpty && urls.allSatisfy { url in
            url.standardizedFileURL.pathComponents.dropFirst(root).contains { ignoredChangeFolders.contains($0) }
        }
    }

    private func folderChanged(_ urls: [URL]) {
        guard let folder else { return }
        if kind == .changes, !showing {
            stale = true
            return
        }
        // Changes only inside folders the listing leaves out (`npm ci` rewriting node_modules) change nothing shown.
        if !Self.onlyInSkippedFolders(urls, of: folder) {
            if kind == .files { Task { await reload() } }
            if mode == .git || selected?.mode == .git { loadGit() }
        }
        reloadChangedFiles()
    }

    /// What was put off while Changes was hidden.
    private func catchUp() {
        guard stale, folder != nil else { return }
        stale = false
        if mode == .git || selected?.mode == .git { loadGit() }
        reloadChangedFiles()
        updateShownDiff()
    }

    /// Open files that changed on disk load again (the date tells).
    private func reloadChangedFiles() {
        for tab in tabs where tab.requested {
            guard let url = url(tab.path) else { continue }
            if FileContent.modified(url) != tab.modified { load(tab.id) }
        }
    }

    // MARK: Actions

    func openInDefaultApp(_ path: String) {
        if let url = url(path) { NSWorkspace.shared.open(url) }
    }

    func revealInFinder(_ path: String) {
        if let url = url(path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func copyPath(_ path: String, relative: Bool) {
        guard let url = url(path) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(relative ? path : url.path, forType: .string)
    }
}

// MARK: Changes (ADR 0145)

extension FilesModel {
    /// The Session's changed files (from its transcript, `AppModel.changes`; nil until read), listed by path.
    func setSessionChanges(_ changes: [FileChange]?) {
        guard changes != sessionChanges else { return }
        sessionChanges = changes
        sessionRows = folder.map { Self.rows(of: changes ?? [], in: $0) } ?? []
        sourceGeneration += 1
        updateShownDiff()
    }

    /// The Session's changes as rows: paths relative to the folder (absolute outside it), by path. A file that's gone
    /// can't be opened.
    static func rows(of changes: [FileChange], in folder: URL) -> [ChangeRow] {
        changes.map { change in
            let path = ReviewText.relative(change.path, to: folder)
            let exists = FileManager.default.fileExists(atPath: change.path)
            let written = change.edits.first { !$0.failed }?.kind == .write
            return ChangeRow(path: path, kind: !exists ? .deleted : written ? .added : .modified,
                             added: change.added, removed: change.removed)
        }
        .sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }

    /// Lists git's changes again: one run at a time, and one more after it when asked meanwhile (the folder's
    /// events come every second while Claude works; git's runs aren't stopped by cancelling).
    func loadGit() {
        guard let folder else { return }
        guard showing else {
            stale = true
            return
        }
        guard let repo = GitRepo.find(containing: folder) else {
            git = .notRepository
            return
        }
        if case .idle = git { git = .loading }
        guard gitRun == nil else {
            gitAgain = true
            return
        }
        let run = UUID()
        gitRun = run
        Task { [weak self] in
            let result: GitState
            do {
                let changes = try await repo.changes(in: folder)
                result = .loaded(tracked: changes.tracked.map { change in
                    let kind: ChangeRow.Kind = switch change.kind {
                    case .modified: .modified
                    case .added: .added
                    case .deleted: .deleted
                    }
                    return ChangeRow(path: change.path, kind: kind, added: change.added, removed: change.removed)
                }, untracked: changes.untracked)
            } catch {
                result = .failed(String(describing: error))
            }
            guard let self, self.gitRun == run else { return }
            self.gitRun = nil
            guard self.folder == folder else { return }
            if result != self.git {
                self.git = result
                self.sourceGeneration += 1
                self.updateShownDiff()
            }
            self.gitRefreshes += 1  // untracked files on screen are counted again if they changed
            if self.gitAgain {
                self.gitAgain = false
                self.loadGit()
            }
        }
    }

    /// The row for `path` in the list shown (nil in the tree, or when the file didn't change).
    func changeRow(_ path: String) -> ChangeRow? { changeRow(path, in: mode) }

    /// The row for `path` in a list (nil in the tree, or when the file didn't change).
    func changeRow(_ path: String, in mode: Mode) -> ChangeRow? {
        switch mode {
        case .files: return nil
        case .session: return sessionRows.first { $0.path == path }
        case .git:
            guard case .loaded(let tracked, let untracked) = git else { return nil }
            if let row = tracked.first(where: { $0.path == path }) { return row }
            guard untracked.contains(path) else { return nil }
            return ChangeRow(path: path, kind: .untracked, added: lineCounts[path] ?? nil, removed: 0)
        }
    }

    // MARK: Untracked files' lines

    /// Counts the lines of these untracked files off the main thread (the list asks for the rows it shows; a
    /// folder can hold thousands), batched per turn of the run loop. A file counted already is counted again only
    /// when its date changed.
    func countLines(_ paths: [String]) {
        guard folder != nil else { return }
        let fresh = paths.filter { !countQueue.contains($0) }
        guard !fresh.isEmpty else { return }
        let first = countWanted.isEmpty
        countWanted.formUnion(fresh)
        if first { Task { [weak self] in self?.countWantedLines() } }
    }

    private func countWantedLines() {
        guard let folder, !countWanted.isEmpty else { return }
        let wanted = Array(countWanted)
        countWanted = []
        countQueue.formUnion(wanted)
        let known = countDates
        Task { [weak self] in
            let counted = await Task.detached(priority: .utility) { () -> [(String, Date?, Int?)] in
                wanted.compactMap { path in
                    let url = folder.appending(path: path)
                    let date = FileContent.modified(url)
                    if let known = known[path], known == date { return nil }
                    return (path, date, FileContent.lineCount(url))
                }
            }.value
            guard let self, self.folder == folder else { return }
            self.countQueue.subtract(wanted)
            guard !counted.isEmpty else { return }
            for (path, date, lines) in counted {
                self.countDates[path] = date
                self.lineCounts[path] = lines
            }
            self.countsGeneration += 1
        }
    }

    // MARK: The shown tab's diff

    /// A diff tab's diff (nil for a file's tab, or until it's worked out). While its text is read again (it
    /// changed, or its tab was left) the last one stays until the new one is worked out, so the removed lines don't
    /// go and come back. A file that has no changes (any more) has an empty one.
    func diff(for file: OpenFile) -> LineChanges? {
        guard let shown = shownDiff, shown.id == file.id else { return nil }
        return shown.changes
    }

    /// The lines a diff tab shows while unchanged ones fold (ADR 0145): its changes and the lines around them,
    /// `keep` (code comments' lines, 0-based) and the lines shown from folds. Nil shows the whole file: a file's tab,
    /// the whole file asked for, or nothing changed.
    func folds(for file: OpenFile, keep: IndexSet = IndexSet()) -> LineFolds? {
        guard file.isDiff, !wholeFile, let shown = shownDiff, shown.id == file.id, !shown.changes.isEmpty else { return nil }
        return LineFolds(changes: shown.changes, lineCount: shown.lineCount, keep: keep.union(file.expanded))
    }

    /// A diff tab waiting for its diff: it shows nothing until then (folded, it'd show the whole file first).
    func waitsForDiff(_ file: OpenFile) -> Bool {
        file.isDiff && !wholeFile && shownDiff?.id != file.id
    }

    /// Opens `path`'s diff for the list shown and scrolls to its first change once it's worked out; while the tab is
    /// closed, once it opens.
    func openChange(_ path: String) {
        let id = TabID(path: path, mode: mode)
        if folder == nil {
            openOnAttach = (path, true)
        } else if id == selected, let file = selectedFile, let diff = diff(for: file), let first = Self.lines(diff).first {
            reveal(path, first)
        } else {
            revealOnDiff = id
            open(path, mode: id.mode)
        }
    }

    /// Scrolls to the change after (`step` 1) or before (-1) the one last scrolled to, if it's still in view, else
    /// the middle of the view; past the last, back to the first.
    func showChange(_ step: Int) {
        guard let path = selected?.path, let file = selectedFile, let diff = diff(for: file) else { return }
        let targets = Self.lines(diff)
        guard let first = targets.first, let last = targets.last else { return }
        let visible = visibleLines?.path == path ? visibleLines?.lines : nil
        let reference: Int = if let lastChange, lastChange.path == path, visible?.contains(lastChange.line) ?? true {
            lastChange.line
        } else {
            middleLine ?? 0
        }
        let target = step > 0 ? targets.first { $0 > reference } ?? first : targets.last { $0 < reference } ?? last
        reveal(path, target)
    }

    private func reveal(_ path: String, _ line: Int) {
        lastChange = (path, line)
        show(path, line: line)
    }

    /// The line each change is scrolled to (1-based): its first added line, in the middle with the removed ones just
    /// above it; removed lines alone, the line they're drawn under.
    static func lines(_ diff: LineChanges) -> [Int] {
        diff.starts.map { diff.added.contains($0) ? $0 + 1 : max(1, $0) }
    }

    /// Works out the shown diff tab's diff (off the main thread: git, or finding the Session's edits in the text),
    /// unless it has it for this text already. A git diff tab waits for git's list.
    func updateShownDiff() {
        guard let file = selectedFile, file.isDiff, let folder else {
            diffTask?.cancel()
            diffKey = nil
            if shownDiff != nil { shownDiff = nil }
            return
        }
        guard case .text(let text)? = file.content else {
            // Its text is being read: the last diff of the same tab stays until the new one is worked out.
            diffTask?.cancel()
            diffKey = nil
            if shownDiff != nil, shownDiff?.id != file.id { shownDiff = nil }
            return
        }
        if file.mode == .git {
            guard showing else {
                stale = true
                return
            }
            if case .idle = git { loadGit() }
        }
        // Waits for git's list or the Session's changes: their arrival works it out (`sourceGeneration`).
        if file.mode == .git, git == .loading { return }
        if file.mode == .session, sessionChanges == nil { return }
        let key = DiffKey(id: file.id, version: file.version, source: sourceGeneration)
        guard key != diffKey else { return }
        diffKey = key
        diffTask?.cancel()
        let id = file.id, path = file.path
        let session = id.mode == .session ? sessionChanges?.first { ReviewText.relative($0.path, to: folder) == path } : nil
        let row = changeRow(path, in: id.mode)
        diffTask = Task { [weak self] in
            let changes: LineChanges
            switch id.mode {
            case .files:
                return
            case .session:
                guard let session else { changes = LineChanges(); break }
                changes = await Task.detached(priority: .userInitiated) { LineChanges(session: session, text: text) }.value
            case .git:
                switch row?.kind {
                case .untracked?, .added?:
                    changes = .allAdded(lines: LineChanges.lineCount(of: text))
                case .modified?:
                    let hunks = try? await GitRepo.find(containing: folder)?.hunks(of: path, in: folder)
                    changes = hunks.map(LineChanges.init(hunks:)) ?? LineChanges()
                case .deleted?, nil:
                    changes = LineChanges()
                }
            }
            let lines = await Task.detached(priority: .userInitiated) { LineChanges.lineCount(of: text) }.value
            guard let self, !Task.isCancelled, self.diffKey == key else { return }
            self.shownDiff = (id, changes, lines)
            // Waits for a diff: the Session's changes may come after the file's text.
            if self.revealOnDiff == id, let first = Self.lines(changes).first {
                self.revealOnDiff = nil
                self.reveal(path, first)
            }
        }
    }

    struct DiffKey: Equatable {
        var id: TabID
        var version: Int
        var source: Int
    }
}
