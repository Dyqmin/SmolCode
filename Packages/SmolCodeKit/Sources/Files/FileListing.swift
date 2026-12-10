import Foundation
import Git

/// The files of a folder, as the Files panel shows them (ADR 0112): relative paths, sorted for the tree index,
/// with git's change marks.
public struct FileListing: Sendable, Equatable {
    public var folder: URL
    /// Relative paths, sorted by UTF-8 bytes (`FileTree` relies on it).
    public var paths: [String]
    public var marks: [String: FileMark]
    /// Listed by git (else by walking the folder).
    public var fromGit: Bool
    /// The walk stopped at `walkLimit` files.
    public var truncated: Bool

    /// Outside git, a walk stops after this many files.
    public static let walkLimit = 50_000
    /// Folders a walk skips (git's listing skips what `.gitignore` says instead).
    public static let skippedFolders: Set<String> = [".git", ".hg", ".svn", "node_modules", ".build", "DerivedData"]

    public init(folder: URL, paths: [String], marks: [String: FileMark] = [:], fromGit: Bool, truncated: Bool = false) {
        self.folder = folder
        // git's listing comes sorted: keep its array rather than a sorted copy.
        let sorted = zip(paths, paths.dropFirst()).allSatisfy { !FileTree.precedes($1, $0) }
        self.paths = sorted ? paths : paths.sorted(by: FileTree.precedes)
        self.marks = marks
        self.fromGit = fromGit
        self.truncated = truncated
    }

    /// Lists `folder`: git's view when it's in a repository and git works, else a walk.
    public static func load(_ folder: URL) async -> FileListing {
        if let repo = GitRepo.find(containing: folder) {
            async let files = repo.files(in: folder)
            async let marks = repo.marks(in: folder)
            if let files = try? await files {
                return FileListing(folder: folder, paths: files, marks: (try? await marks) ?? [:], fromGit: true)
            }
        }
        return await Task.detached(priority: .userInitiated) { walk(folder) }.value
    }

    static func walk(_ folder: URL) -> FileListing {
        var paths: [String] = []
        let root = folder.standardizedFileURL.path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else {
            return FileListing(folder: folder, paths: [], fromGit: false)
        }
        var truncated = false
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if skippedFolders.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true || values?.isSymbolicLink == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(root + "/") else { continue }
            paths.append(String(path.dropFirst(root.count + 1)))
            if paths.count >= walkLimit { truncated = true; break }
        }
        return FileListing(folder: folder, paths: paths, fromGit: false, truncated: truncated)
    }
}
