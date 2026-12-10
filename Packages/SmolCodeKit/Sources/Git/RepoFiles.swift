import Foundation

/// How git sees a changed file, for the Files panel's markers (ADR 0112).
public enum FileMark: Sendable, Equatable {
    /// Changed, renamed or in conflict.
    case modified
    /// New: untracked or added.
    case added
}

extension GitRepo {
    /// The files under `folder` the way the user's editor shows them: tracked and untracked, without what
    /// `.gitignore` hides or what's deleted, each once, sorted by UTF-8 bytes. Paths are relative to `folder`.
    /// Two `git ls-files` runs (ADR 0112).
    public func files(in folder: URL) async throws -> [String] {
        async let listed = Self.runData(in: folder, ["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
        async let deleted = Self.runData(in: folder, ["ls-files", "-z", "--deleted"])
        let gone = Set(Self.paths(try await deleted))
        var paths = Self.paths(try await listed)
        // In place: a large repo lists tens of thousands of paths, and every copy or set of them stays in the
        // footprint as freed pages malloc keeps. git prints the tracked files sorted, the untracked ones after.
        paths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        // A file both staged and changed is listed once per stage in a conflict; keep one.
        var kept = 0
        for i in paths.indices where (kept == 0 || paths[i] != paths[kept - 1]) && !gone.contains(paths[i]) {
            paths.swapAt(kept, i)
            kept += 1
        }
        paths.removeLast(paths.count - kept)
        return paths
    }

    /// The NUL-separated paths of a `-z` listing, read from its bytes into an array of the exact size (no
    /// `String` of the whole output, no array of substrings).
    static func paths(_ output: Data) -> [String] {
        output.withUnsafeBytes { bytes in
            var paths: [String] = []
            paths.reserveCapacity(bytes.reduce(0) { $1 == 0 ? $0 + 1 : $0 })
            var start = 0
            for end in bytes.indices where bytes[end] == 0 {
                if end > start { paths.append(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)) }
                start = end + 1
            }
            return paths
        }
    }

    /// Changed files under `folder`, relative to it, from `git status`. Deleted files aren't listed (they're
    /// not in the tree).
    public func marks(in folder: URL) async throws -> [String: FileMark] {
        // `status --porcelain` paths are relative to the repository root; the prefix is `folder`'s place in it.
        async let prefixOutput = Self.run(in: folder, ["rev-parse", "--show-prefix"])
        async let statusOutput = Self.run(in: folder, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."])
        let prefix = try await prefixOutput.trimmingCharacters(in: .newlines)
        return Self.parseStatus(try await statusOutput, prefix: prefix)
    }

    /// `git status --porcelain=v1 -z` entries: `XY path`, and for renames and copies a second NUL-ended field
    /// with the old path.
    static func parseStatus(_ output: String, prefix: String) -> [String: FileMark] {
        var marks: [String: FileMark] = [:]
        var fields = output.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let field = fields.next() {
            guard field.count > 3 else { continue }
            let x = field[field.startIndex], y = field[field.index(after: field.startIndex)]
            let path = String(field.dropFirst(3))
            if x == "R" || x == "C" { _ = fields.next() }  // the old path
            let mark: FileMark? = switch (x, y) {
            case ("?", "?"), ("A", _): .added
            case ("D", _), (_, "D"): nil
            case ("!", "!"): nil
            default: .modified
            }
            guard let mark, path.hasPrefix(prefix) else { continue }
            marks[String(path.dropFirst(prefix.count))] = mark
        }
        return marks
    }
}
