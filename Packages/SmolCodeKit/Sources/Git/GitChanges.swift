import Foundation

/// A file that differs from `HEAD` under a folder, for the Changes tab's Git list (ADR 0145).
public struct GitChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case modified, added, deleted }
    /// Relative to the folder.
    public var path: String
    public var kind: Kind
    /// Lines added and removed against `HEAD`; nil for a binary file.
    public var added: Int?
    public var removed: Int?

    public init(path: String, kind: Kind, added: Int?, removed: Int?) {
        self.path = path
        self.kind = kind
        self.added = added
        self.removed = removed
    }
}

/// What differs from `HEAD` under a folder: the tracked files that changed (staged or not) and the untracked ones
/// (not ignored), each sorted by UTF-8 bytes, paths relative to the folder.
public struct GitChanges: Sendable, Equatable {
    public var tracked: [GitChange]
    public var untracked: [String]

    public init(tracked: [GitChange] = [], untracked: [String] = []) {
        self.tracked = tracked
        self.untracked = untracked
    }
}

/// One hunk of `git diff -U0`: where it sits in the old and new file (1-based, as git writes them; a count of 0
/// puts the start just before the change) and the old file's lines it removes.
public struct DiffHunk: Sendable, Equatable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var removed: [String]

    public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, removed: [String]) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.removed = removed
    }
}

extension GitRepo {
    /// What differs from `HEAD` under `folder` (ADR 0145): `git diff --numstat` and `--name-status` against `HEAD`
    /// (an empty tree before the first commit) and the untracked files, three runs side by side.
    public func changes(in folder: URL) async throws -> GitChanges {
        let base = try await Self.diffBase(in: folder)
        let flags = ["-z", "--relative", "--no-renames", "--no-ext-diff", "--no-textconv", base]
        async let numstat = Self.runData(in: folder, ["diff", "--numstat"] + flags)
        async let status = Self.runData(in: folder, ["diff", "--name-status"] + flags)
        async let untracked = Self.runData(in: folder, ["ls-files", "-z", "--others", "--exclude-standard"])
        var tracked = Self.parseChanges(numstat: try await numstat, status: try await status)
        tracked.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        var others = Self.paths(try await untracked).filter { !RepoWorktrees.contains($0) }
        others.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return GitChanges(tracked: tracked, untracked: others)
    }

    /// `path`'s hunks against `HEAD`, from `git diff -U0` (no context lines). None for a binary or unchanged file.
    public func hunks(of path: String, in folder: URL) async throws -> [DiffHunk] {
        let base = try await Self.diffBase(in: folder)
        // `:(literal)`: a name with `*` or `?` is the file, not a pattern.
        let output = try await Self.runData(in: folder, ["diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv",
                                                         "--relative", base, "--", ":(literal)" + path])
        return Self.parseHunks(output)
    }

    /// `HEAD`, or before the first commit the empty tree (`git hash-object -t tree /dev/null`, which also suits a
    /// SHA-256 repository).
    static func diffBase(in folder: URL) async throws -> String {
        if (try? await run(in: folder, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])) != nil { return "HEAD" }
        return try await run(in: folder, ["hash-object", "-t", "tree", "/dev/null"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `--numstat -z` (`added<TAB>removed<TAB>path` NUL, `-` for a binary file's counts) and `--name-status -z`
    /// (`X` NUL `path` NUL) of the same diff, without renames.
    static func parseChanges(numstat: Data, status: Data) -> [GitChange] {
        var kinds: [String: GitChange.Kind] = [:]
        var fields = paths(status).makeIterator()
        while let code = fields.next(), let path = fields.next() {
            kinds[path] = switch code.first {
            case "A": .added
            case "D": .deleted
            default: .modified
            }
        }
        return paths(numstat).compactMap { record in
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let path = String(parts[2])
            return GitChange(path: path, kind: kinds[path] ?? .modified, added: Int(parts[0]), removed: Int(parts[1]))
        }
    }

    /// The hunks of a `git diff -U0` of one file: `@@ -a,b +c,d @@` headers and their `-` lines; the file headers
    /// before the first hunk, `+` lines and `\ No newline at end of file` are skipped.
    static func parseHunks(_ output: Data) -> [DiffHunk] {
        var hunks: [DiffHunk] = []
        output.withUnsafeBytes { bytes in
            var start = 0
            while start < bytes.count {
                let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
                let line = UnsafeRawBufferPointer(rebasing: bytes[start..<end])
                start = end + 1
                guard let first = line.first else { continue }
                if first == UInt8(ascii: "@"), let hunk = header(line) {
                    hunks.append(hunk)
                } else if first == UInt8(ascii: "-"), !hunks.isEmpty {
                    var text = line.dropFirst()
                    if text.last == 0x0D { text = text.dropLast() }  // CRLF files
                    hunks[hunks.count - 1].removed.append(String(decoding: UnsafeRawBufferPointer(rebasing: text), as: UTF8.self))
                }
            }
        }
        return hunks
    }

    /// `@@ -a[,b] +c[,d] @@ …`: a missing count is 1.
    private static func header(_ line: UnsafeRawBufferPointer) -> DiffHunk? {
        let text = String(decoding: line, as: UTF8.self)
        guard text.hasPrefix("@@ -") else { return nil }
        let parts = text.dropFirst(3).split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("-"), parts[1].hasPrefix("+") else { return nil }
        func range(_ part: Substring) -> (Int, Int)? {
            let numbers = part.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = Int(numbers[0]) else { return nil }
            guard numbers.count > 1 else { return (start, 1) }
            return Int(numbers[1]).map { (start, $0) }
        }
        guard let old = range(parts[0]), let new = range(parts[1]) else { return nil }
        return DiffHunk(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1, removed: [])
    }
}
