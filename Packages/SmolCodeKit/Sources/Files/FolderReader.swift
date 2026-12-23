import Foundation

/// A folder or file in the Files tab's tree. Only the path is stored: an open tree holds one per row.
public struct FileEntry: Sendable, Hashable, Identifiable {
    /// Relative to the Session's folder; a folder's has no trailing slash.
    public var path: String
    public var isFolder: Bool
    public var id: String { path }
    /// The last path component.
    public var name: String { String(path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]) }

    public init(path: String, isFolder: Bool) {
        self.path = path
        self.isFolder = isFolder
    }
}

/// Reads one folder at a time from disk, so the tree costs what's open in it, not what the repository holds (ADR 0203).
public enum FolderReader {
    /// Never shown: git's own data (a folder, or a worktree's file) and Finder's.
    static let hiddenNames: Set<String> = [".git", ".DS_Store"]
    /// Version control's, dependency and build folders: Find in Files skips them, and changes only inside them don't
    /// run git again.
    public static let skippedFolders: Set<String> = [".git", ".hg", ".svn", "node_modules", ".build", "DerivedData"]

    /// What's directly in `folder` (relative to `root`; "" is `root`): folders first, then files, each in Finder's
    /// order. A symbolic link is a file, so the tree can't loop. Nil when it can't be read (gone, not allowed).
    public static func read(_ folder: String, in root: URL) -> [FileEntry]? {
        let path = folder.isEmpty ? root.path : root.path + "/" + folder
        // `readdir`, not `FileManager`: a `URL` with its resource values per file cost far more memory than the rows.
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        let prefix = folder.isEmpty ? "" : folder + "/"
        var items: [(name: String, isFolder: Bool)] = []
        while let item = readdir(dir) {
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(item.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name != ".", name != "..", !hiddenNames.contains(name) else { continue }
            var isFolder = item.pointee.d_type == DT_DIR
            if item.pointee.d_type == DT_UNKNOWN {  // some network volumes don't say
                var info = stat()
                isFolder = lstat(path + "/" + name, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            }
            items.append((name, isFolder))
        }
        // Comparing bridges each name to an `NSString`: let them go with the folder.
        autoreleasepool {
            items.sort { a, b in
                a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        return items.map { FileEntry(path: prefix + $0.name, isFolder: $0.isFolder) }
    }
}
