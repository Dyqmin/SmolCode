import Foundation

/// Where Claude Code, its desktop app and this app put a repository's worktrees: `.claude/worktrees` in it (ADR 0204).
public enum RepoWorktrees {
    public static let folder = ".claude/worktrees"

    /// Whether `path` (relative to a Session's folder) is a `.claude/worktrees` folder or inside one, at any depth.
    public static func contains(_ path: String) -> Bool {
        guard path.contains(folder) else { return false }
        return ("/" + path + "/").contains("/" + folder + "/")
    }

    /// The worktree `path` (absolute) is in: the folder right under the last `.claude/worktrees`. Nil outside one.
    public static func worktree(holding path: String) -> String? {
        guard let range = path.range(of: "/" + folder + "/", options: .backwards) else { return nil }
        let name = path[range.upperBound...].prefix { $0 != "/" }
        return name.isEmpty ? nil : String(path[..<range.upperBound]) + name
    }

    /// Words that say nothing about the task.
    private static let filler: Set<String> = [
        "a", "an", "and", "can", "could", "for", "hey", "hi", "i", "in", "is", "it", "let", "lets", "like", "me", "my", "of",
        "on", "please", "s", "so", "that", "the", "this", "to", "us", "want", "we", "with", "would", "you",
    ]

    /// A folder and branch name from what the Session was asked: its first few telling words in plain ASCII, then
    /// `suffix`, so a name is never used twice. `fallback` (the branch it starts from) names it when no words are left.
    public static func name(for task: String, fallback: String, suffix: String) -> String {
        for text in [task, fallback] {
            let words = words(text)
            if !words.isEmpty { return (words + [suffix]).joined(separator: "-") }
        }
        return "worktree-" + suffix
    }

    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        var length = 0
        for token in text.prefix(500).split(whereSeparator: \.isWhitespace) where !token.contains("://") {
            // A path (`@src/login.ts`) is known by its last part.
            let part = token.split(separator: "/").last.map(String.init) ?? ""
            let ascii = part.applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower"), reverse: false) ?? part.lowercased()
            let pieces = ascii.replacingOccurrences(of: "'", with: "")
                .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
            for piece in pieces where !filler.contains(piece) {
                guard words.count < 4, length + piece.count <= 32 else { return words.isEmpty ? [String(piece.prefix(32))] : words }
                words.append(piece)
                length += piece.count + 1
            }
        }
        return words
    }
}

/// A worktree the app made for a new Session (ADRs 0060, 0204). The app keeps only the path; the rest is read from its
/// folder and git.
public struct AppWorktree: Sendable, Equatable, Identifiable {
    public var id: String { path.path }
    /// The worktree's folder (the Session's cwd).
    public let path: URL
    /// The repository it was made from. Nil when git's link is broken (the repo moved or was deleted).
    public let mainRepo: URL?
    /// The worktree's branch; nil when detached or broken.
    public let branch: String?

    /// Every folder under `folder` (the app's support folder, where worktrees were made before ADR 0204) and those of
    /// `made` that still exist, oldest first. A folder that isn't a worktree any more is listed with no repo, so it can
    /// still be cleaned up.
    public static func list(in folder: URL, made: [URL] = []) -> [AppWorktree] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return (names + made)
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { created($0) < created($1) }
            .map(at)
    }

    /// The worktree whose folder is `dir` (files only, no process).
    public static func at(_ dir: URL) -> AppWorktree {
        let repo = GitRepo.find(containing: dir).flatMap { $0.root.standardizedFileURL == dir.standardizedFileURL ? $0 : nil }
        return AppWorktree(path: dir, mainRepo: repo?.mainRoot, branch: repo?.currentBranch)
    }

    private static func created(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    /// Files with changes, untracked included (what removing the worktree would lose). Nil when broken.
    public func changedFiles() async -> Int? {
        guard mainRepo != nil, let repo = GitRepo.find(containing: path) else { return nil }
        guard let out = try? await repo.git("status", "--porcelain") else { return nil }
        return out.isEmpty ? 0 : out.split(separator: "\n").count
    }

    /// Commits on the branch that no other branch has, so removing the branch would lose them. Nil when broken.
    public func unmergedCommits() async -> Int? {
        guard let branch, let main = mainRepo.flatMap(GitRepo.find(containing:)) else { return nil }
        guard let out = try? await main.git("rev-list", "--count", branch, "--not", "--exclude=\(branch)", "--branches")
        else { return nil }
        return Int(out)
    }

    /// Removes the worktree (`git worktree remove`, `--force` to drop changes) and its branch when nothing
    /// would be lost (`git branch -d`). Returns whether the branch was kept. A broken folder is just deleted.
    @discardableResult
    public func remove(force: Bool) async throws -> Bool {
        guard let mainRepo, let main = GitRepo.find(containing: mainRepo) else {
            try FileManager.default.removeItem(at: path)
            return false
        }
        if force { try await main.git("worktree", "remove", "--force", path.path) }
        else { try await main.git("worktree", "remove", path.path) }
        guard let branch else { return false }
        do { try await main.git("branch", "-d", branch); return false } catch { return true }
    }
}

extension GitRepo {
    /// The main working tree: for a worktree, the repo its `gitdir` lives in (`<main>/.git/worktrees/<name>`).
    public var mainRoot: URL {
        let parts = gitDir.pathComponents
        if parts.count >= 3, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" {
            return gitDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return root
    }

    /// Adds a worktree in the main working tree's `.claude/worktrees`, on a new branch made from `base`, and keeps that
    /// folder out of git's sight first, so it never shows as untracked files.
    public func addWorktree(named name: String, newBranch: String, from base: String) async throws -> URL {
        try excludeWorktrees()
        let path = mainRoot.appending(path: RepoWorktrees.folder).appending(path: name)
        try await addWorktree(at: path, newBranch: newBranch, from: base)
        return path
    }

    /// Adds `.claude/worktrees/` to the repository's own `info/exclude` (never a tracked file) unless a line there covers it.
    func excludeWorktrees() throws {
        let file = commonDir.appending(path: "info/exclude")
        var data = (try? Data(contentsOf: file)) ?? Data()
        let covered = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("**/") { line.removeFirst(3) } else if line.hasPrefix("/") { line.removeFirst() }
            if line.hasSuffix("/") { line.removeLast() }
            return line == RepoWorktrees.folder || line == ".claude"
        }
        guard !covered else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let last = data.last, last != UInt8(ascii: "\n") { data.append(UInt8(ascii: "\n")) }
        data.append(contentsOf: "\(RepoWorktrees.folder)/\n".utf8)
        try data.write(to: file)
    }
}
