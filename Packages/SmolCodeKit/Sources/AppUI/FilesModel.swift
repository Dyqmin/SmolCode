import AppKit
import Files
import Foundation
import Git
import Highlighting
import ReadModel

/// The state of the side pane's Files tab or of its Changes tab, an object each (ADRs 0112, 0145, 0196): the open files,
/// the list beside the viewer (the folder's tree; or the Session's or git's changes), and the shown file's diff in
/// Changes. It holds data only while its tab exists (`attach`); `detach` stops watching and lets the tree, git's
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
        /// Another one on every (re)load, so views can tell a new text from the same one; 0 until first loaded. Never one the file had in a tab
        /// closed before.
        var version = 0
        /// Its first load has started (it was selected).
        var requested = false
        var id: TabID { TabID(path: path, mode: mode) }
        var isDiff: Bool { mode != .files }
    }

    /// At most this many tabs; opening another closes the oldest.
    static let maxTabs = 8

    let kind: Kind

    /// Reads an open file, off the main thread. Tests hold it back.
    typealias Read = @Sendable (URL) async -> FileContent.Snapshot
    @ObservationIgnored private let readFile: Read

    init(kind: Kind = .files, readFile: @escaping Read = { url in
        await Task.detached(priority: .userInitiated) { FileContent.snapshot(url) }.value
    }) {
        self.kind = kind
        self.readFile = readFile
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
    /// The tree's folders read so far, by path ("" is the Session's folder): the open ones, and those opened before
    /// (ADR 0203). `generation` tells when one changes.
    @ObservationIgnored private var folders: [String: [FileEntry]] = [:]
    /// Bumped when a folder already read has other contents (the tree updates it).
    private(set) var generation = 0
    /// Bumped when git's marks or what it ignores change (the tree redraws its rows).
    private(set) var marksGeneration = 0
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
    /// Folders to read (again), and the run reading them.
    @ObservationIgnored private var toRead: Set<String> = []
    @ObservationIgnored private var readRun: UUID?
    /// Git's marks of the files, and the `git status` in flight (one at a time, ADR 0169: `marksAgain` asks for one more).
    @ObservationIgnored private var marks: [String: FileMark] = [:]
    @ObservationIgnored private var marksRun: UUID?
    @ObservationIgnored private var marksAgain = false
    @ObservationIgnored private var gitPrefix: String?
    /// The names git ignores directly in each folder read, the folders to ask it about, and the run asking.
    @ObservationIgnored private var ignored: [String: Set<String>] = [:]
    /// The names the ignore rules match but git tracks: not dimmed while git is asked again.
    @ObservationIgnored private var trackedMatches: [String: Set<String>] = [:]
    @ObservationIgnored private var toCheck: Set<String> = []
    @ObservationIgnored private var checkRun: UUID?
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
    /// How far down each list is scrolled (`FileOutline` keeps it).
    @ObservationIgnored var scrolled: [Mode: CGFloat] = [:]
    /// Open tabs, the selected one, expanded folders, the lists' scroll positions and what git ignores (dimmed from the start, then checked) per folder, restored when its panel
    /// opens again.
    @ObservationIgnored private var saved: [URL: (tabs: [TabID], selected: TabID?, expanded: Set<String>, scrolled: [Mode: CGFloat],
                                              ignored: [String: Set<String>], trackedMatches: [String: Set<String>])] = [:]

    // MARK: Lifecycle

    /// Shows `folder` (the selected Session's): reads its open folders, watches it and reopens its files.
    func attach(_ folder: URL) {
        guard folder != self.folder else { return }
        detach()
        self.folder = folder
        let state = saved[folder]
        expanded = state?.expanded ?? []
        scrolled = state?.scrolled ?? [:]
        ignored = state?.ignored ?? [:]
        trackedMatches = state?.trackedMatches ?? [:]
        let watcher = FolderWatcher(folder: folder) { [weak self] changes in
            Task { @MainActor in self?.folderChanged(changes) }
        }
        watcher.start()
        self.watcher = watcher
        if kind == .files {  // Changes shows no tree
            read(expanded.filter { path in Self.parents(of: path).allSatisfy(expanded.contains) }.union([""]))
            loadMarks()
        }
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
        reads = [:]
        if let folder { saved[folder] = (tabs.map(\.id), selected, expanded, scrolled, ignored, trackedMatches) }
        folder = nil
        stale = false
        folders = [:]
        toRead = []
        readRun = nil
        marks = [:]
        folderMarks = [:]
        marksRun = nil
        marksAgain = false
        gitPrefix = nil
        ignored = [:]
        trackedMatches = [:]
        toCheck = []
        checkRun = nil
        tabs = []
        selected = nil
        expanded = []
        scrolled = [:]
        sessionRows = []
        git = .idle
        gitRun = nil
        gitAgain = false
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

    // MARK: Tree

    /// What's directly in `folder` ("" is the Session's folder), read from disk the first time it's asked for.
    func children(of folder: String) -> [FileEntry] {
        _ = generation  // a view that shows them follows their changes
        if let known = folders[folder] { return known }
        guard let root = self.folder else { return [] }
        let entries = FolderReader.read(folder, in: root) ?? []
        folders[folder] = entries
        checkIgnored([folder])
        return entries
    }

    /// `folder`'s contents if they were read already.
    func loadedChildren(of folder: String) -> [FileEntry]? { folders[folder] }

    /// Reads `paths` (again) off the main thread, one batch at a time: what's asked for meanwhile goes in the next.
    private func read(_ paths: Set<String>) {
        toRead.formUnion(paths)
        guard readRun == nil, !toRead.isEmpty, let root = folder else { return }
        let run = UUID()
        readRun = run
        let batch = toRead
        toRead = []
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                batch.map { ($0, FolderReader.read($0, in: root)) }
            }.value
            guard let self, self.readRun == run else { return }
            self.readRun = nil
            var changed: Set<String> = []
            for (path, entries) in read where self.folders[path] != entries {
                self.folders[path] = entries  // nil: it's gone, and its parent no longer shows it
                if entries == nil { self.ignored[path] = nil } else { changed.insert(path) }
            }
            if !changed.isEmpty {
                self.generation += 1
                self.checkIgnored(changed)
            }
            self.read([])
        }
    }

    /// The folders above `path`, without the Session's.
    private static func parents(of path: String) -> [String] {
        path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
    }

    // MARK: Git's marks

    func mark(_ path: String) -> FileMark? { marks[path] }

    /// A folder's mark: modified when anything in it is, else added when something new is in it.
    func folderMark(_ path: String) -> FileMark? { folderMarks[path] }

    /// Whether git ignores `path`, or a folder above it.
    func isIgnored(_ path: String) -> Bool {
        _ = marksGeneration  // a view that shows it follows its changes
        guard !ignored.isEmpty else { return false }
        return (Self.parents(of: path) + [path]).contains { step in
            let (folder, name) = Self.split(step)
            return ignored[folder]?.contains(name) == true
        }
    }

    /// Asks git for the marks: one run at a time, and one more after it when asked meanwhile, so a burst of events
    /// (a build, a checkout) can't pile up git processes (ADR 0169). The tree never waits for it.
    private func loadMarks() {
        guard let folder else { return }
        guard marksRun == nil else {
            marksAgain = true
            return
        }
        let run = UUID()
        marksRun = run
        let known = gitPrefix
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> (prefix: String, marks: [String: FileMark])? in
                guard GitRepo.find(containing: folder) != nil else { return nil }
                var prefix = known
                if prefix == nil { prefix = try? await GitRepo.prefix(of: folder) }
                guard let prefix, let marks = try? await GitRepo.marks(in: folder, prefix: prefix) else { return nil }
                return (prefix, marks)
            }.value
            guard let self, self.marksRun == run else { return }
            self.marksRun = nil
            if let result {  // a failed run keeps the marks shown
                self.gitPrefix = result.prefix
                if result.marks != self.marks {
                    self.marks = result.marks
                    self.folderMarks = Self.folderMarks(result.marks)
                    self.marksGeneration += 1
                }
            }
            if self.marksAgain {
                self.marksAgain = false
                self.loadMarks()
            }
        }
    }

    /// Asks git which of the entries of `paths` (folders read already) it ignores, one run at a time. Inside an ignored
    /// folder everything is, so there's nothing to ask. What the ignore rules match is dimmed right away; then git says
    /// which of it is tracked, and so not ignored, which takes long in a large repository.
    private func checkIgnored(_ paths: Set<String>) {
        toCheck.formUnion(paths)
        guard checkRun == nil, !toCheck.isEmpty, let root = folder else { return }
        let batch = toCheck.filter { !isIgnored($0) }.compactMap { path in folders[path].map { (path: path, entries: $0) } }
        toCheck = []
        guard !batch.isEmpty else { return }
        let run = UUID()
        checkRun = run
        Task { [weak self] in
            let matched = await Self.matchingIgnoreRules(batch, in: root)
            guard let self, self.checkRun == run else { return }
            let asked = batch.map(\.path)
            self.setIgnored(asked) { (matched[$0] ?? []).subtracting(self.trackedMatches[$0] ?? []) }
            if !matched.isEmpty {
                let ignored = await Self.ignored(matched, in: root)
                guard self.checkRun == run else { return }
                for path in asked {
                    let tracked = (matched[path] ?? []).subtracting(ignored[path] ?? [])
                    self.trackedMatches[path] = tracked.isEmpty ? nil : tracked
                }
                self.setIgnored(asked) { ignored[$0] ?? [] }
            }
            self.checkRun = nil
            self.checkIgnored([])
        }
    }

    private func setIgnored(_ paths: [String], _ names: (String) -> Set<String>) {
        var changed = false, freed = false
        for path in paths where folders[path] != nil {
            let old = ignored[path] ?? [], new = names(path)
            guard old != new else { continue }
            ignored[path] = new.isEmpty ? nil : new
            changed = true
            if !old.isSubset(of: new) { freed = true }
        }
        if changed { marksGeneration += 1 }
        // A folder not ignored any more: what's in it wasn't asked about.
        if freed { toCheck.formUnion(folders.keys) }
    }

    /// The names the ignore rules match in each folder (none: no entry): one git run for all of them, or one each when git
    /// refuses the lot (a submodule's files can only be asked about from inside it).
    private nonisolated static func matchingIgnoreRules(_ folders: [(path: String, entries: [FileEntry])], in root: URL) async -> [String: Set<String>] {
        guard GitRepo.find(containing: root) != nil else { return [:] }
        // Lazily: each path is made as git's input is written, not all of them first.
        let paths = folders.lazy.flatMap { folder in folder.entries.lazy.map { $0.path(in: folder.path) } }
        if let all = try? await GitRepo.matchingIgnoreRules(paths, in: root) { return byFolder(all) }
        var result: [String: Set<String>] = [:]
        for folder in folders {
            let found = try? await GitRepo.matchingIgnoreRules(folder.entries.lazy.map(\.name), in: root.appending(path: folder.path))
            if let found, !found.isEmpty { result[folder.path] = found }
        }
        return result
    }

    /// Of the names the ignore rules match, those git ignores (it doesn't track them); all of them when it can't say.
    private nonisolated static func ignored(_ matched: [String: Set<String>], in root: URL) async -> [String: Set<String>] {
        let paths = matched.flatMap { folder, names in names.map { folder.isEmpty ? $0 : folder + "/" + $0 } }
        if let all = try? await GitRepo.ignored(paths, in: root) { return byFolder(all) }
        var result: [String: Set<String>] = [:]
        for (folder, names) in matched {
            result[folder] = (try? await GitRepo.ignored(names, in: root.appending(path: folder))) ?? names
        }
        return result
    }

    private nonisolated static func byFolder(_ paths: Set<String>) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for path in paths {
            let (folder, name) = split(path)
            result[folder, default: []].insert(name)
        }
        return result
    }

    /// A path's folder ("" is the Session's) and name.
    private nonisolated static func split(_ path: String) -> (folder: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    /// Folder marks, worked out once per `git status`.
    @ObservationIgnored private var folderMarks: [String: FileMark] = [:]

    private static func folderMarks(_ marks: [String: FileMark]) -> [String: FileMark] {
        var folders: [String: FileMark] = [:]
        for (path, mark) in marks {
            for folder in parents(of: path) where folders[folder] != .modified { folders[folder] = mark }
        }
        return folders
    }

    // MARK: Open files

    /// A file's URL: relative to the folder, or absolute (a file outside it the Session edited).
    func url(_ path: String) -> URL? {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder?.appending(path: path)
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
        stopLoading(id)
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

    /// The read each tab waits for: an older one that ends later has an older text.
    @ObservationIgnored private var reads: [TabID: Int] = [:]
    /// Counts reads and versions. Never starts over: a tab can be closed and opened, or the folder left and shown again, while a read is under way.
    @ObservationIgnored private var lastNumber = 0
    private func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    /// Queued highlights per tab, cancelled when their tab is left.
    @ObservationIgnored private var highlights: [TabID: Task<PackedSpans, Never>] = [:]

    /// What's under way for a tab isn't wanted any more.
    private func stopLoading(_ id: TabID) {
        reads[id] = nil
        highlights.removeValue(forKey: id)?.cancel()
    }

    private func dropText(_ i: Int) {
        stopLoading(tabs[i].id)
        tabs[i].content = nil
        tabs[i].requested = false
        tabs[i].version = nextNumber()
    }

    /// Reads the file off the main thread, shows it, then highlights it (unless it kept spans for this version, or
    /// the file's other tab has them).
    private func load(_ id: TabID) {
        let path = id.path
        guard let url = url(path) else { return }
        let number = nextNumber()
        reads[id] = number
        Task { [weak self, readFile] in
            let read = await readFile(url)
            let content = read.content, modified = read.modified
            guard let self, self.reads[id] == number, let i = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.reads[id] = nil
            var keep = self.tabs[i].spans != nil && modified != nil && modified == self.tabs[i].modified
            if !keep, modified != nil,
               let other = self.tabs.first(where: { $0.path == path && $0.id != id && $0.spans != nil && $0.modified == modified }) {
                self.tabs[i].spans = other.spans
                keep = true
            }
            self.tabs[i].content = content
            self.tabs[i].modified = modified
            if !keep { self.tabs[i].spans = nil }
            let version = self.nextNumber()
            self.tabs[i].version = version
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

    /// Folders inside which changes don't run git again; `.git` does (a commit or stage moves the marks).
    static let ignoredChangeFolders = FolderReader.skippedFolders.subtracting([".git"])

    /// Every change lies inside an ignored folder, at any depth.
    static func onlyInSkippedFolders(_ changes: [String]) -> Bool {
        !changes.isEmpty && changes.allSatisfy { path in
            path.split(separator: "/").contains { ignoredChangeFolders.contains(String($0)) }
        }
    }

    private func folderChanged(_ changes: [String]) {
        guard folder != nil else { return }
        if kind == .changes, !showing {
            stale = true
            return
        }
        // Of the folders the tree has read, the changed ones and those below them (`mv dist.tmp dist` only names the
        // folder it's in).
        read(Set(folders.keys.filter { folder in
            changes.contains { $0.isEmpty || folder == $0 || folder.hasPrefix($0 + "/") }
        }))
        // `npm ci` rewriting node_modules moves no marks.
        if !Self.onlyInSkippedFolders(changes) {
            if kind == .files {
                loadMarks()
                checkIgnored(Set(folders.keys))  // a .gitignore may have changed
            }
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
