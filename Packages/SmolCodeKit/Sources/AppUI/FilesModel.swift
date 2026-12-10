import AppKit
import Files
import Foundation
import Git
import Highlighting

/// The Files panel's state (ADR 0112): the listing of the Session's folder, the filter, the open files and the
/// expanded folders. It holds data only while the panel is open (`attach`); `detach` stops watching and lets the
/// listing and the open files go, keeping just which files were open per folder.
@MainActor @Observable
final class FilesModel {
    /// An open file in a tab. `content` is nil while it loads; `spans` nil until highlighted.
    struct OpenFile: Identifiable, Equatable {
        var path: String
        var content: FileContent?
        var spans: PackedSpans?
        var modified: Date?
        /// Bumped on every (re)load, so views can tell a new text from the same one; 0 until first loaded.
        var version = 0
        /// Its first load has started (it was selected).
        var requested = false
        var id: String { path }
    }

    /// At most this many tabs; opening another closes the oldest.
    static let maxTabs = 8

    private(set) var folder: URL?
    private(set) var listing: FileListing?
    private(set) var tree: FileTree?
    /// Bumped when the listing's files change (the tree reloads).
    private(set) var generation = 0
    /// Bumped when only git's marks change (the tree redraws its rows).
    private(set) var marksGeneration = 0
    private(set) var loading = false
    /// The filter's text; while it isn't empty the tree shows `results` instead of folders.
    var query = "" { didSet { if query != oldValue { refilter() } } }
    private(set) var results: [FuzzyMatch.Result] = []
    private(set) var tabs: [OpenFile] = []
    private(set) var selected: String?
    /// Expanded folders (relative paths), kept across re-lists.
    var expanded: Set<String> = []
    /// A line to scroll to in a file (a code comment's chip); a new token scrolls again.
    private(set) var reveal: (path: String, line: Int, token: Int)?
    /// A file to open when the panel attaches (asked for while it was closed); survives `detach`.
    @ObservationIgnored private var openOnAttach: String?

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    /// The last highlight started: the next one waits for it, so only one runs at a time.
    @ObservationIgnored private var lastHighlight: Task<Void, Never>?
    /// Open tabs, the selected one and expanded folders per folder, restored when its panel opens again.
    @ObservationIgnored private var saved: [URL: (tabs: [String], selected: String?, expanded: Set<String>)] = [:]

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
        Task { await reload() }
        for path in state?.tabs ?? [] { open(path, select: false) }
        if let path = state?.selected ?? tabs.last?.path { select(path) }
        if let path = openOnAttach {
            openOnAttach = nil
            open(path)
        }
    }

    /// Opens `path`; while the panel is closed, once it opens.
    func show(_ path: String) {
        if folder == nil { openOnAttach = path } else { open(path) }
    }

    /// Opens `path` and scrolls to `line`; while the panel is closed, once it opens.
    func show(_ path: String, line: Int) {
        if folder == nil { openOnAttach = path } else { open(path) }
        reveal = (path, line, (reveal?.token ?? 0) + 1)
    }

    /// Stops watching and lets the folder's data go (the panel closed or the Session changed).
    func detach() {
        watcher?.stop()
        watcher = nil
        filterTask?.cancel()
        lastHighlight = nil
        for task in highlights.values { task.cancel() }
        highlights = [:]
        if let folder { saved[folder] = (tabs.map(\.path), selected, expanded) }
        folder = nil
        listing = nil
        tree = nil
        results = []
        tabs = []
        selected = nil
        expanded = []
        query = ""
        loading = false
    }

    /// Lists the folder again.
    func reload() async {
        guard let folder else { return }
        loading = listing == nil
        let listing = await FileListing.load(folder)
        guard folder == self.folder else { return }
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
                refilter()
            }
            folderMarks = Self.folderMarks(listing.marks)
        }
        loading = false
    }

    // MARK: Filter

    private func refilter() {
        filterTask?.cancel()
        guard !query.isEmpty, let paths = listing?.paths else {
            results = []
            return
        }
        let query = query
        filterTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { FuzzyMatch.filter(paths, query: query) }.value
            guard !Task.isCancelled, let self, self.query == query else { return }
            self.results = found
        }
    }

    // MARK: Open files

    func url(_ path: String) -> URL? { folder?.appending(path: path) }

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

    var selectedFile: OpenFile? { tabs.first { $0.path == selected } }

    /// Opens `path` in a tab (or selects its tab). A tab's file loads when it's first selected, so tabs
    /// restored with the folder cost nothing until they're looked at.
    func open(_ path: String, select: Bool = true) {
        if !tabs.contains(where: { $0.path == path }) {
            if tabs.count >= Self.maxTabs, let oldest = tabs.first(where: { $0.path != selected }) { close(oldest.path) }
            tabs.append(OpenFile(path: path))
        }
        if select { self.select(path) }
    }

    func select(_ path: String) {
        // The tab left lets its text go but keeps its packed spans (memory: only the shown file's text is held);
        // it reads the text again when selected, and keeps the spans if the file didn't change.
        if let previous = selected, previous != path, let i = tabs.firstIndex(where: { $0.path == previous }) {
            dropText(i)
        }
        selected = path
        if let i = tabs.firstIndex(where: { $0.path == path }), !tabs[i].requested {
            tabs[i].requested = true
            load(path)
        }
    }

    func close(_ path: String) {
        guard let i = tabs.firstIndex(where: { $0.path == path }) else { return }
        tabs.remove(at: i)
        if selected == path {
            selected = nil
            if !tabs.isEmpty { select(tabs[min(i, tabs.count - 1)].path) }
        }
    }

    /// Queued highlights per path, cancelled when their tab is left.
    @ObservationIgnored private var highlights: [String: Task<PackedSpans, Never>] = [:]

    private func dropText(_ i: Int) {
        highlights.removeValue(forKey: tabs[i].path)?.cancel()
        tabs[i].content = nil
        tabs[i].requested = false
        tabs[i].version += 1
    }

    /// Reads the file off the main thread, shows it, then highlights it (unless it kept spans for this version).
    private func load(_ path: String) {
        guard let url = url(path) else { return }
        Task { [weak self] in
            let (content, modified) = await Task.detached(priority: .userInitiated) {
                (FileContent.read(url), FileContent.modified(url))
            }.value
            guard let self, let i = self.tabs.firstIndex(where: { $0.path == path }), self.url(path) == url,
                  self.tabs[i].requested else { return }
            let keep = self.tabs[i].spans != nil && modified != nil && modified == self.tabs[i].modified
            self.tabs[i].content = content
            self.tabs[i].modified = modified
            if !keep { self.tabs[i].spans = nil }
            self.tabs[i].version += 1
            let version = self.tabs[i].version
            guard !keep, case .text(let text) = content, let language = CodeLanguage(path: path) else { return }
            let previous = self.lastHighlight
            let work = Task.detached(priority: .utility) { () -> PackedSpans in
                await previous?.value
                guard !Task.isCancelled else { return PackedSpans() }  // the tab was left before its turn
                return Highlighter.shared.packedSpans(for: text, language: language)
            }
            self.highlights[path] = work
            self.lastHighlight = Task { _ = await work.value }
            let spans = await work.value
            guard let j = self.tabs.firstIndex(where: { $0.path == path }), self.tabs[j].version == version else { return }
            self.tabs[j].spans = spans
        }
    }

    // MARK: Changes on disk

    private func folderChanged(_ urls: [URL]) {
        guard folder != nil else { return }
        Task { await reload() }
        // Open files that changed on disk load again (their folder changed; the date tells).
        for tab in tabs where tab.requested {
            guard let url = url(tab.path) else { continue }
            if FileContent.modified(url) != tab.modified { load(tab.path) }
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
