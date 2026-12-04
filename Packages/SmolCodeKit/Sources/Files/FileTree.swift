import Foundation

/// The tree over a listing's sorted paths: a folder's children are found by binary search when it's expanded,
/// so nothing per folder is built ahead (a large repo has tens of thousands of paths).
public struct FileTree: Sendable {
    public struct Entry: Sendable, Hashable, Identifiable {
        public var name: String
        /// Relative path; a folder's has no trailing slash.
        public var path: String
        public var isFolder: Bool
        public var id: String { path }

        public init(name: String, path: String, isFolder: Bool) {
            self.name = name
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
        var entries: [Entry] = []
        var i = lowerBound(prefix)
        while i < paths.count, paths[i].hasPrefix(prefix) {
            let rest = paths[i].dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                entries.append(Entry(name: name, path: prefix + name, isFolder: true))
                // Skip the folder's contents: "/" + 1 is "0", so "<name>0" sorts right after all of "<name>/…".
                i = lowerBound(prefix + name + "0")
            } else {
                entries.append(Entry(name: String(rest), path: paths[i], isFolder: false))
                i += 1
            }
        }
        return entries.sorted { a, b in
            a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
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
