import AppCore
import Foundation
import Git

/// Applies a new Session's branch choice before its first launch (ADR 0060). Apart from `DraftStore`: it runs `git`, and has to know where
/// other Sessions run.
@MainActor
final class DraftCheckoutCoordinator {
    private let drafts: DraftStore
    /// The folders of the other Sessions of ours that have a process (headless or terminal).
    private let foldersInUse: (_ except: SessionID) -> [URL]
    /// For the worktrees list, as soon as one exists.
    private let worktreeMade: (URL) -> Void

    init(drafts: DraftStore, foldersInUse: @escaping (_ except: SessionID) -> [URL], worktreeMade: @escaping (URL) -> Void) {
        self.drafts = drafts
        self.foldersInUse = foldersInUse
        self.worktreeMade = worktreeMade
    }

    /// A worktree in the repo's `.claude/worktrees` (ADR 0204) on a new branch made from the chosen one (the folder untouched), or
    /// `git switch` in the folder, refused with uncommitted changes or while another Session of ours runs there. Throws before anything is
    /// launched or filed. Nothing to do without a draft, or once its worktree is made.
    func checkOut(_ id: SessionID) async throws {
        guard let draft = drafts[id], draft.worktreePath == nil, let folder = draft.folder, let repo = draft.repo else { return }
        let current = repo.currentBranch
        if draft.worktree {
            guard let base = draft.branch ?? current else { throw DraftCheckoutError.detached }
            let name = RepoWorktrees.name(for: draft.task, fallback: base, suffix: String(id.rawValue.prefix(6)).lowercased())
            do {
                let path = try await repo.addWorktree(named: name, newBranch: "\(AppIdentity.name.lowercased())/\(name)", from: base)
                worktreeMade(path)
                drafts.worktreeMade(at: path, from: folder, for: id)
            } catch {
                throw DraftCheckoutError.git("Couldn't make a worktree from \(base)", error)
            }
            return
        }
        guard let branch = draft.branch, branch != current else { return }
        let name = folder.lastPathComponent
        if isInUse(repo.root, except: id) { throw DraftCheckoutError.busy(branch: branch, folder: name) }
        do {
            if try await repo.hasTrackedChanges() { throw DraftCheckoutError.uncommitted(branch: branch, folder: name) }
            try await repo.switchBranch(branch)
        } catch let error as DraftCheckoutError {
            throw error
        } catch {
            throw DraftCheckoutError.git("Couldn't switch \(name) to \(branch)", error)
        }
    }

    /// Whether another Session runs in the checkout at `root`. One in a worktree inside it doesn't count: it has its own branch.
    private func isInUse(_ root: URL, except id: SessionID) -> Bool {
        let prefix = root.standardizedFileURL.path
        return foldersInUse(id).contains { folder in
            let path = folder.standardizedFileURL.path
            guard path == prefix || path.hasPrefix(prefix + "/") else { return false }
            return !RepoWorktrees.contains(String(path.dropFirst(prefix.count + 1)))
        }
    }
}
