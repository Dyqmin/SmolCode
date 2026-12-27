import AppCore
import Foundation
import Git
import SessionIndex

extension AppModel {
    func transcriptMoved(to file: URL, of id: SessionID) async {
        await selection.showMoved(to: file, of: id)
        sideChats.transcriptMoved(of: id)
    }

    /// For a harness whose files name only the branch a Session started on, the one checked out while it works is noted here: its
    /// pull requests are found by it (ADR 0217).
    func noteBranch(of id: SessionID) {
        guard let branch = cwd(of: id).flatMap(GitRepo.find(containing:))?.currentBranch else { return }
        try? store.noteBranch(branch, of: id)
    }

    /// Lines were added.
    func transcriptWritten(_ id: SessionID) {
        sideChats.transcriptWritten(id)
        selection.transcriptWritten(id)
    }
}
