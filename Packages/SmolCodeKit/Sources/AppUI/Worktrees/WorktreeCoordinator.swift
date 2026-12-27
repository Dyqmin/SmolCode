import AppCore
import Foundation
import Git
import SessionIndex

/// One worktree the app made, with what removing it would lose (ADR 0061).
struct WorktreeRow: Identifiable, Equatable {
    var id: String { worktree.id }
    let worktree: AppWorktree
    /// The Session that runs in it (by cwd), if any.
    let session: SessionID?
    let sessionTitle: String?
    /// A process of ours runs there: removal is refused.
    let running: Bool
    /// Changed files (untracked included); nil when git couldn't tell.
    let changedFiles: Int?
    /// Commits only on the worktree's branch; nil when git couldn't tell.
    let unmergedCommits: Int?
}

/// The worktrees the app made for new Sessions (ADRs 0061, 0204): which there are, whose they are, and removing them.
@MainActor
final class WorktreeCoordinator {
    struct Needs {
        /// A process of ours runs the Session, headless or in a terminal.
        var isRunning: @MainActor (SessionID) -> Bool
        /// A plain shell is open in the folder.
        var hasTerminal: @MainActor (URL) -> Bool
    }

    private let store: SessionIndexStore
    private let defaults: UserDefaults
    /// Where the app kept them before ADR 0204.
    private let folder: URL
    private let drafts: DraftStore
    private let workspaces: WorkspaceStore
    private let needs: Needs

    init(store: SessionIndexStore, defaults: UserDefaults, folder: URL, drafts: DraftStore, workspaces: WorkspaceStore, needs: Needs) {
        self.store = store
        self.defaults = defaults
        self.folder = folder
        self.drafts = drafts
        self.workspaces = workspaces
        self.needs = needs
    }

    /// Worktrees the app made in repos' `.claude/worktrees`, which it shares with Claude Code and its desktop app: only
    /// ours are listed, so removing never offers someone else's.
    private var madeWorktrees: [String] {
        get { defaults.object(forKey: "madeWorktrees") as? [String] ?? [] }
        set { defaults.set(newValue, forKey: "madeWorktrees") }
    }

    func remember(_ path: URL) {
        // Those removed since, here or by hand, go.
        madeWorktrees = madeWorktrees.filter { FileManager.default.fileExists(atPath: $0) && $0 != path.path } + [path.path]
    }

    /// The worktrees the app made, in the repos and in its old `Worktrees` folder, with their Sessions and git state. Runs `git status` and
    /// `git rev-list` once per worktree, only when the list is opened.
    func rows() async -> [WorktreeRow] {
        let worktrees = AppWorktree.list(in: folder, made: madeWorktrees.map { URL(fileURLWithPath: $0) })
        guard !worktrees.isEmpty else { return [] }
        let records = (try? store.sessions()) ?? []
        var rows: [WorktreeRow] = []
        for w in worktrees {
            let path = PathNormalizer.normalize(w.path.path)
            let record = records.first { $0.cwd.map(PathNormalizer.normalize) == path }
            let id = record.map { SessionID($0.id) }
                ?? drafts.newSessions.first { PathNormalizer.normalize($0.value.path) == path }?.key
            let running = id.map(needs.isRunning) ?? false
            rows.append(WorktreeRow(worktree: w, session: id, sessionTitle: record.flatMap { workspaces.sidebar.names[$0.id] ?? $0.title ?? $0.firstPrompt },
                                    running: running, changedFiles: await w.changedFiles(),
                                    unmergedCommits: await w.unmergedCommits()))
        }
        return rows
    }

    /// Removes a worktree and, when nothing would be lost, its branch. Returns a note for the list, or throws
    /// git's refusal.
    func remove(_ row: WorktreeRow, force: Bool) async throws -> String? {
        if row.running { throw GitRepo.Failure(message: "Its Session is running. Stop it first.") }
        if needs.hasTerminal(row.worktree.path) {
            throw GitRepo.Failure(message: "A terminal is open in it. Close its tab in the side pane first.")
        }
        let kept = try await row.worktree.remove(force: force)
        guard kept, let branch = row.worktree.branch else { return nil }
        return "Kept the branch \(branch): it has commits no other branch has. Delete it with git branch -D \(branch)."
    }
}
