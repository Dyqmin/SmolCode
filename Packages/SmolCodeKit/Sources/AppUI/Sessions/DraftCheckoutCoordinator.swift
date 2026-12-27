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
    /// The folders of the starts under way: they have no process yet, or not for sure.
    private var starting: [SessionID: URL] = [:]
    /// For the worktrees list, as soon as one exists.
    private let worktreeMade: (URL) -> Void
    /// The app's status line.
    private let show: (String) -> Void

    init(drafts: DraftStore, foldersInUse: @escaping (_ except: SessionID) -> [URL], worktreeMade: @escaping (URL) -> Void, show: @escaping (String) -> Void) {
        self.drafts = drafts
        self.foldersInUse = foldersInUse
        self.worktreeMade = worktreeMade
        self.show = show
    }

    /// A worktree in the repo's `.claude/worktrees` (ADR 0204) on a new branch made from the chosen one (the folder untouched), or
    /// `git switch` in the folder, refused with uncommitted changes or while another Session of ours runs or starts there. Throws before
    /// anything is launched or filed. Nothing to do without a draft, or once its worktree is made.
    ///
    /// The choice can change while git works: then the last one counts, and a folder that was left gets its branch back (`putBack`).
    ///
    /// From here until `startEnded` nobody else switches the folder the Session starts in; `folder` is that of one that's no draft.
    func checkOut(_ id: SessionID, in folder: URL? = nil) async throws {
        while true {
            // A worktree still to be made leaves its folder alone.
            starting[id] = drafts[id].map { $0.worktreePath ?? ($0.worktree ? nil : $0.folder) } ?? folder
            guard let draft = drafts[id], draft.worktreePath == nil, let folder = draft.folder, let repo = draft.repo else { return }
            if draft.worktree {
                do { try await makeWorktree(for: id, draft, of: folder, in: repo) } catch {
                    if drafts[id]?.folder == folder { throw error }
                }
                continue  // done, unless another folder was picked
            }
            guard let branch = draft.branch, branch != repo.currentBranch else { return }
            if try await switchBranch(for: id, to: branch, of: folder, in: repo) { return }
        }
    }

    private func makeWorktree(for id: SessionID, _ draft: NewSessionDraft, of folder: URL, in repo: GitRepo) async throws {
        guard let base = draft.branch ?? repo.currentBranch else { throw DraftCheckoutError.detached }
        let name = RepoWorktrees.name(for: draft.task, fallback: base, suffix: String(id.rawValue.prefix(6)).lowercased())
        do {
            let path = try await repo.addWorktree(named: name, newBranch: "\(AppIdentity.name.lowercased())/\(name)", from: base)
            worktreeMade(path)
            drafts.worktreeMade(at: path, from: folder, for: id)
        } catch {
            throw DraftCheckoutError.git("Couldn't make a worktree from \(base)", error)
        }
    }

    /// False: something else was chosen meanwhile, which is still to be done.
    private func switchBranch(for id: SessionID, to branch: String, of folder: URL, in repo: GitRepo) async throws -> Bool {
        let name = folder.lastPathComponent, original = (branch: repo.currentBranch, commit: repo.head)
        var isStillChosen: Bool { drafts[id].map { $0.folder == folder && $0.branch == branch && !$0.worktree } ?? true }
        if isInUse(repo.root, except: id) { throw DraftCheckoutError.busy(branch: branch, folder: name) }
        drafts.switching.insert(id)
        defer { drafts.switching.remove(id) }
        do {
            let changed = try await repo.hasTrackedChanges()
            guard isStillChosen else { return false }
            if changed { throw DraftCheckoutError.uncommitted(branch: branch, folder: name) }
            try await repo.switchBranch(branch)
            if isStillChosen { return true }
        } catch {
            if isStillChosen { throw error is DraftCheckoutError ? error : DraftCheckoutError.git("Couldn't switch \(name) to \(branch)", error) }
        }
        // Another branch of the same folder is switched to from here.
        if let now = drafts[id], now.folder == folder, now.branch != nil, !now.worktree { return false }
        await putBack(repo, name, on: original, from: branch, for: id)
        return false
    }

    /// Undoes a switch whose folder the Session doesn't work in after all. Never over changes made since, or under another Session: then
    /// the folder stays as it is and the user is told.
    private func putBack(_ repo: GitRepo, _ name: String, on original: (branch: String?, commit: String?), from branch: String, for id: SessionID) async {
        guard repo.currentBranch == branch, let back = original.branch ?? original.commit else { return }  // it was never switched, or again since
        func stays(_ why: String) { show("Couldn't switch \(name) back to \(original.branch ?? String(back.prefix(8))): \(why). It stays on \(branch).") }
        do {
            if try await repo.hasTrackedChanges() { return stays("it has uncommitted changes") }
            if isInUse(repo.root, except: id) { return stays("another Session is running or starting in it") }
            if original.branch != nil { try await repo.switchBranch(back) } else { try await repo.detach(at: back) }
        } catch { stays("\(error)") }
    }

    /// The start is over, whatever became of it: a process that runs is known by itself.
    func startEnded(_ id: SessionID) { starting[id] = nil }

    /// Whether another Session runs or starts in the checkout at `root`. One in a worktree inside it doesn't count: it has its own branch.
    private func isInUse(_ root: URL, except id: SessionID) -> Bool {
        // The same folder may be known by a link to it.
        let prefix = root.resolvingSymlinksInPath().path
        return (foldersInUse(id) + starting.filter { $0.key != id }.values).contains { folder in
            let path = folder.resolvingSymlinksInPath().path
            guard path == prefix || path.hasPrefix(prefix + "/") else { return false }
            return !RepoWorktrees.contains(String(path.dropFirst(prefix.count + 1)))
        }
    }
}
