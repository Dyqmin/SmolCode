import Foundation
import Git

/// A folder or file in the Files tab's tree, by name: an open tree holds one per row, so the path of the folder they're in is
/// kept once, by whoever holds them.
public struct FileEntry: Sendable, Hashable {
    public var name: String
    public var isFolder: Bool

    public init(name: String, isFolder: Bool) {
        self.name = name
        self.isFolder = isFolder
    }

    /// Its path relative to the Session's folder, given the path of the folder it's in ("" is the Session's).
    public func path(in folder: String) -> String { folder.isEmpty ? name : folder + "/" + name }
}

/// Reads one folder at a time from disk, so the tree costs what's open in it, not what the repository holds (ADR 0203).
public enum FolderReader {
    /// Never shown: git's own data (a folder, or a worktree's file) and Finder's.
    static let hiddenNames: Set<String> = [".git", ".DS_Store"]
    /// Version control's, dependency and build folders: Find in Files skips them, and changes only inside them don't
    /// run git again.
    public static let skippedFolders: Set<String> = [".git", ".hg", ".svn", "node_modules", ".build", "DerivedData"]

    /// What's directly in `folder` (relative to `root`; "" is `root`): folders first, then files, each in Finder's
    /// order. `.claude/worktrees` is left out: other checkouts of the same repository, each its own Session's (ADR 0204).
    /// A symbolic link is a file, so the tree can't loop. Nil when it can't be read (gone, not allowed).
    public static func read(_ folder: String, in root: URL) -> [FileEntry]? {
        let path = folder.isEmpty ? root.path : root.path + "/" + folder
        // `readdir`, not `FileManager`: a `URL` with its resource values per file cost far more memory than the rows.
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        var items: [FileEntry] = []
        let inClaudeFolder = path.hasSuffix("/.claude")
        while let item = readdir(dir) {
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(item.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name != ".", name != "..", !hiddenNames.contains(name),
                  !(inClaudeFolder && name == "worktrees") else { continue }
            var isFolder = item.pointee.d_type == DT_DIR
            if item.pointee.d_type == DT_UNKNOWN {  // some network volumes don't say
                var info = stat()
                isFolder = lstat(path + "/" + name, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            }
            items.append(FileEntry(name: name, isFolder: isFolder))
        }
        // Comparing bridges each name to an `NSString`: let them go with the folder.
        autoreleasepool {
            items.sort { a, b in
                a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        return items
    }
}
