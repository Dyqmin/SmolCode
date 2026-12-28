import AppCore
import Files
import Foundation
import Git

/// What git says about the rows of the file tree: which files are new or changed, and what it ignores (ADRs 0169, 0203). It knows the
/// folders the tree has read, never the tree itself, which doesn't wait for it.
@MainActor @Observable
final class FileTreeGitStatus {
    /// What git ignores, kept when the folder is left so it's dimmed from the start when it shows again.
    struct Ignored: Equatable {
        /// The names git ignores directly in each folder.
        var names: [String: Set<String>] = [:]
        /// The names the ignore rules match but git tracks: not dimmed while git is asked again.
        var tracked: [String: Set<String>] = [:]
    }

    /// Bumped when the marks or what's ignored change (the tree redraws its rows).
    private(set) var generation = 0
    @ObservationIgnored private(set) var ignored = Ignored()
    /// The folders the tree has read, with what's in them.
    @ObservationIgnored var folders: () -> [String: [FileEntry]] = { [:] }

    @ObservationIgnored private var folder: URL?
    /// The marks by file and by folder, and the `git status` in flight (one at a time, ADR 0169: `marksAgain` asks for one more).
    @ObservationIgnored private var marks: [String: FileMark] = [:]
    @ObservationIgnored private var folderMarks: [String: FileMark] = [:]
    @ObservationIgnored private var marksRun: UUID?
    @ObservationIgnored private var marksAgain = false
    @ObservationIgnored private var gitPrefix: String?
    /// The folders to ask git about, and the run asking.
    @ObservationIgnored private var toCheck: Set<String> = []
    @ObservationIgnored private var checkRun: UUID?

    func attach(_ folder: URL, ignored: Ignored) {
        detach()
        self.folder = folder
        self.ignored = ignored
    }

    /// A run under way finds it isn't wanted any more.
    func detach() {
        folder = nil
        ignored = Ignored()
        marks = [:]
        folderMarks = [:]
        marksRun = nil
        marksAgain = false
        gitPrefix = nil
        toCheck = []
        checkRun = nil
    }

    /// The folder at `path` is gone.
    func forget(_ path: String) { ignored.names[path] = nil }

    /// Folders inside which changes don't run git again; `.git` does (a commit or stage moves the marks).
    static let ignoredChangeFolders = FolderReader.skippedFolders.subtracting([".git"])

    /// Every change lies inside an ignored folder, at any depth.
    static func onlyInSkippedFolders(_ changes: [String]) -> Bool {
        !changes.isEmpty && changes.allSatisfy { path in
            path.split(separator: "/").contains { ignoredChangeFolders.contains(String($0)) }
        }
    }

    func mark(_ path: String) -> FileMark? { marks[path] }

    /// A folder's mark: modified when anything in it is, else added when something new is in it.
    func folderMark(_ path: String) -> FileMark? { folderMarks[path] }

    /// Whether git ignores `path`, or a folder above it.
    func isIgnored(_ path: String) -> Bool {
        _ = generation  // a view that shows it follows its changes
        guard !ignored.names.isEmpty else { return false }
        return (RelativePath.parents(of: path) + [path]).contains { step in
            let (folder, name) = RelativePath.split(step)
            return ignored.names[folder]?.contains(name) == true
        }
    }

    /// Asks git for the marks: one run at a time, and one more after it when asked meanwhile, so a burst of events
    /// (a build, a checkout) can't pile up git processes (ADR 0169). The tree never waits for it.
    func loadMarks() {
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
                    self.generation += 1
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
    func checkIgnored(_ paths: Set<String>) {
        toCheck.formUnion(paths)
        guard checkRun == nil, !toCheck.isEmpty, let root = folder else { return }
        let known = folders()
        let batch = toCheck.filter { !isIgnored($0) }.compactMap { path in known[path].map { (path: path, entries: $0) } }
        toCheck = []
        guard !batch.isEmpty else { return }
        let run = UUID()
        checkRun = run
        Task { [weak self] in
            let matched = await Self.matchingIgnoreRules(batch, in: root)
            guard let self, self.checkRun == run else { return }
            let asked = batch.map(\.path)
            self.setIgnored(asked) { (matched[$0] ?? []).subtracting(self.ignored.tracked[$0] ?? []) }
            if !matched.isEmpty {
                let answer = await Self.ignored(matched, in: root)
                guard self.checkRun == run else { return }
                for path in asked {
                    let tracked = (matched[path] ?? []).subtracting(answer[path] ?? [])
                    self.ignored.tracked[path] = tracked.isEmpty ? nil : tracked
                }
                self.setIgnored(asked) { answer[$0] ?? [] }
            }
            self.checkRun = nil
            self.checkIgnored([])
        }
    }

    private func setIgnored(_ paths: [String], _ names: (String) -> Set<String>) {
        let known = folders()
        var changed = false, freed = false
        for path in paths where known[path] != nil {
            let old = ignored.names[path] ?? [], new = names(path)
            guard old != new else { continue }
            ignored.names[path] = new.isEmpty ? nil : new
            changed = true
            if !old.isSubset(of: new) { freed = true }
        }
        if changed { generation += 1 }
        // A folder not ignored any more: what's in it wasn't asked about.
        if freed { toCheck.formUnion(known.keys) }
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
            let (folder, name) = RelativePath.split(path)
            result[folder, default: []].insert(name)
        }
        return result
    }

    private static func folderMarks(_ marks: [String: FileMark]) -> [String: FileMark] {
        var folders: [String: FileMark] = [:]
        for (path, mark) in marks {
            for folder in RelativePath.parents(of: path) where folders[folder] != .modified { folders[folder] = mark }
        }
        return folders
    }
}

/// A path below the Session's folder ("" is that folder).
enum RelativePath {
    /// The folders above `path`, without the Session's.
    static func parents(of path: String) -> [String] {
        path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
    }

    /// A path's folder and name.
    static func split(_ path: String) -> (folder: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }
}
