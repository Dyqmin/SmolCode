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
    /// `.gitignore` hides or what's deleted. Paths are relative to `folder`. Two `git ls-files` runs (ADR 0112).
    public func files(in folder: URL) async throws -> [String] {
        async let listed = Self.run(in: folder, ["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
        async let deleted = Self.run(in: folder, ["ls-files", "-z", "--deleted"])
        let gone = Set(try await deleted.split(separator: "\0").map(String.init))
        var seen = Set<String>()
        // A file both staged and changed is listed once per stage in a conflict; keep one.
        return try await listed.split(separator: "\0").map(String.init).filter { !gone.contains($0) && seen.insert($0).inserted }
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
