import AppCore
import Foundation
import Git
import ReadModel
import SessionIndex

extension AppModel {
    /// Shows the file a Session's transcript goes on in: a new one's once its harness made it, or the one a rewind moved it to.
    /// It's read first, so the conversation doesn't blink out.
    func showMovedTranscript(_ file: URL, of id: SessionID) async {
        if let swap = transcriptSwap, swap.file == file { return await swap.task.value }
        // A fork's preview is replaced once its own file is read (`replaceForkPreview`).
        guard let t = transcript, t.sessionID == id, t.preview == nil, t.fileURL.resolvingSymlinksInPath() != file.resolvingSymlinksInPath() else { return }
        let task = Task {
            let next = TranscriptModel(sessionID: id, fileURL: file)
            next.forkOrigin = t.forkOrigin
            next.forkParentTitle = t.forkParentTitle
            await next.refresh()
            guard transcript === t else { return }
            t.stopWatching()
            next.keepOpened(from: t)
            transcript = next
            next.startWatching()
            Task { await next.refresh() }  // what came between
            // Side chats asked after a rewind's cut go under the last row that's left, as with Claude's.
            let cut = driver(of: id).ownLinesStart(in: file)
            guard cut > 0 else { return }
            sideChatBranchOffsets = sideChatBranchOffsets.mapValues { min($0, cut - 1) }
            for (side, s) in startingSideChats where s.parent == id { startingSideChats[side]?.anchorRow = s.anchorRow.map { min($0, cut - 1) } }
        }
        transcriptSwap = (file, task)
        await task.value
        if transcriptSwap?.file == file { transcriptSwap = nil }
    }

    func transcriptMoved(to file: URL, of id: SessionID) async {
        await showMovedTranscript(file, of: id)
        if sideTranscript?.sessionID == id { loadSideTranscript() }
    }

    /// For a harness whose files name only the branch a Session started on, the one checked out while it works is noted here: its
    /// pull requests are found by it (ADR 0217).
    func noteBranch(of id: SessionID) {
        guard let branch = cwd(of: id).flatMap(GitRepo.find(containing:))?.currentBranch else { return }
        try? store.noteBranch(branch, of: id)
    }

    /// Lines were added. A new Session's file appears with its first one, so the watcher starts here.
    func transcriptWritten(_ id: SessionID) {
        if let side = sideTranscript, side.sessionID == id { Task { await side.refresh() } }
        guard let t = transcript, t.sessionID == id, t.preview == nil else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}
