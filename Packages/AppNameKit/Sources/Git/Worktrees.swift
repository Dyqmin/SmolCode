import Foundation

/// A worktree the app made for a new Session (ADR 0060), found by scanning the app's `Worktrees` folder.
/// Nothing is recorded elsewhere: the folder is the list, and git is the source of each worktree's state.
public struct AppWorktree: Sendable, Equatable, Identifiable {
    public var id: String { path.path }
    /// The worktree's folder (the Session's cwd).
    public let path: URL
    /// The repository it was made from. Nil when git's link is broken (the repo moved or was deleted).
    public let mainRepo: URL?
    /// The worktree's branch; nil when detached or broken.
    public let branch: String?

    /// Every folder under `folder`, oldest first. A folder that isn't a worktree any more is listed with no
    /// repo, so it can still be cleaned up.
    public static func list(in folder: URL) -> [AppWorktree] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                      options: [.skipsHiddenFiles]) else { return [] }
        return names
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
    var mainRoot: URL {
        let parts = gitDir.pathComponents
        if parts.count >= 3, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" {
            return gitDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return root
    }
}
