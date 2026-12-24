import Foundation

/// How git sees a changed file, for the Files panel's markers (ADR 0112).
public enum FileMark: Sendable, Equatable {
    /// Changed, renamed or in conflict.
    case modified
    /// New: untracked or added.
    case added
}

extension GitRepo {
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

    /// `folder`'s place in its repository ("" at the top, else ending in "/"), for `marks(in:prefix:)`.
    public static func prefix(of folder: URL) async throws -> String {
        try await run(in: folder, ["rev-parse", "--show-prefix"]).trimmingCharacters(in: .newlines)
    }

    /// Changed files under `folder`, relative to it, from `git status`. Deleted files aren't listed (they're
    /// not in the tree). `status --porcelain` paths are relative to the repository's top, hence `prefix`.
    public static func marks(in folder: URL, prefix: String) async throws -> [String: FileMark] {
        parseStatus(try await run(in: folder, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."]), prefix: prefix)
    }

    /// Which of `paths` (relative to `folder`) the ignore rules match, tracked files too: quick in any repository. Throws
    /// when one of them is in a submodule, which git won't answer for from outside it.
    public static func matchingIgnoreRules(_ paths: some Sequence<String>, in folder: URL) async throws -> Set<String> {
        Set(try await checkIgnore(paths, in: folder, options: ["--no-index"]))
    }

    /// Which of `paths` git ignores; a tracked file never is. Git compares each path with every tracked file (5,000 paths
    /// in a 50,000-file repository: 1.6 s, against 0.02 s by the rules alone), so ask only about what the rules match.
    public static func ignored(_ paths: some Sequence<String>, in folder: URL) async throws -> Set<String> {
        Set(try await checkIgnore(paths, in: folder))
    }

    private static func checkIgnore(_ paths: some Sequence<String>, in folder: URL, options: [String] = []) async throws -> [String] {
        // "./": a name starting with ":" would be read as pathspec magic. Written straight into one buffer: a string per
        // path would stay in the footprint as freed pages.
        var input = Data()
        for path in paths {
            input.append(contentsOf: "./".utf8)
            input.append(contentsOf: path.utf8)
            input.append(0)
        }
        // It exits 1 when none is ignored.
        let output = try await runData(in: folder, ["check-ignore"] + options + ["-z", "--stdin"], input: input, accepting: [0, 1])
        return Self.paths(output).map { String($0.dropFirst(2)) }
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
            guard let mark, path.hasPrefix(prefix), !RepoWorktrees.contains(String(path.dropFirst(prefix.count))) else { continue }
            marks[String(path.dropFirst(prefix.count))] = mark
        }
        return marks
    }
}
