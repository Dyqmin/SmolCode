import Foundation
import Git

/// A new Session before its first prompt (ADR 0047).
struct NewSessionDraft: Equatable {
    /// nil: No folder (a scratch folder is made at the first prompt).
    var folder: URL?
    /// The Section it was started from (its +), if any.
    var sectionID: Int64?
    /// The folder's git repository, found when the folder is chosen. Nil outside git.
    var repo: GitRepo?
    /// The branch to work on; nil: whatever is checked out.
    var branch: String?
    /// `branch` doesn't exist yet: it's made from this one at the first prompt. Nil: it's there.
    var base: String?
    /// Work in a new worktree made from the branch instead of switching the folder.
    var worktree = false
    /// What was typed as the first prompt, to name the worktree after.
    var task = ""
    /// The worktree made at the first prompt; the Session's cwd.
    var worktreePath: URL?
}

/// Why a new Session's branch couldn't be set up. Nothing was sent; the prompt goes back to the composer.
enum DraftCheckoutError: Error, CustomStringConvertible {
    case uncommitted(branch: String, folder: String)
    case busy(branch: String, folder: String)
    case detached
    case git(String, Error)

    var description: String {
        switch self {
        case let .uncommitted(branch, folder):
            "Couldn't switch \(folder) to \(branch): it has uncommitted changes. Commit or stash them, or choose New worktree."
        case let .busy(branch, folder):
            "Couldn't switch \(folder) to \(branch): another Session is running or starting in it. Choose New worktree, or wait for it to stop."
        case .detached: "Couldn't make a worktree: no branch is checked out. Choose a branch first."
        case let .git(what, error): "\(what): \(error)"
        }
    }
}
