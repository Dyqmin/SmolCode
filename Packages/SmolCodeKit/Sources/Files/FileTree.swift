import Foundation

/// The tree over a listing's sorted paths: a folder's children are found by binary search when it's expanded,
/// so nothing per folder is built ahead (a large repo has tens of thousands of paths).
public struct FileTree: Sendable {
    /// A folder or file. Only the path is stored: an expanded tree holds one per row (tens of thousands in a large
    /// repo), and a file's path is the listing's own string.
    public struct Entry: Sendable, Hashable, Identifiable {
        /// Relative path; a folder's has no trailing slash.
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

    public let paths: [String]

    /// `paths` must be sorted with `precedes` (`FileListing` does).
    public init(paths: [String]) { self.paths = paths }

    /// Byte order, in which every path under a folder sits together right after the folder's prefix.
    public static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

    /// Folders first, then files, each in Finder's order.
    public func children(of folder: String) -> [Entry] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        // The names only while sorting.
        var entries: [(name: String, entry: Entry)] = []
        var i = lowerBound(prefix)
        while i < paths.count, paths[i].hasPrefix(prefix) {
            let rest = paths[i].dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                entries.append((name, Entry(path: prefix + name, isFolder: true)))
                // Skip the folder's contents: "/" + 1 is "0", so "<name>0" sorts right after all of "<name>/…".
                i = lowerBound(prefix + name + "0")
            } else {
                entries.append((String(rest), Entry(path: paths[i], isFolder: false)))
                i += 1
            }
        }
        entries.sort { a, b in
            a.entry.isFolder != b.entry.isFolder ? a.entry.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return entries.map(\.entry)
    }

    /// Whether `path` is a listed file.
    public func contains(_ path: String) -> Bool {
        let i = lowerBound(path)
        return i < paths.count && paths[i] == path
    }

    private func lowerBound(_ key: String) -> Int {
        var (low, high) = (0, paths.count)
        while low < high {
            let mid = (low + high) / 2
            if Self.precedes(paths[mid], key) { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
