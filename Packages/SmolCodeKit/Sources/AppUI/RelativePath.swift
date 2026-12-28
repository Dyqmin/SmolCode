import Foundation

/// A path below the Session's folder ("" is that folder).
enum RelativePath {
    /// `path` below `folder`; nil when it is `folder` or outside it. `/tmp/x` and `/private/tmp/x` are one place, whether or not
    /// the file still exists (`standardizingPath` drops `/private` only from what does).
    static func of(_ path: String, in folder: String) -> String? {
        let path = plain(path), folder = plain(folder)
        let base = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(base) && path != base ? String(path.dropFirst(base.count)) : nil
    }

    /// Without `.`, `..`, a trailing slash, or `/private` in front of the folders that `/tmp`, `/var` and `/etc` link to.
    static func plain(_ path: String) -> String {
        let path = (path as NSString).standardizingPath
        for top in ["/private/tmp", "/private/var", "/private/etc"] where path == top || path.hasPrefix(top + "/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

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
