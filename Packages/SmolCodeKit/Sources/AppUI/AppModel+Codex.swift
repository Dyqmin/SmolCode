import AppCore
import AppKit
import Foundation
import Git
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

extension AppModel {
    /// A check that hasn't moved into a driver yet (ADR 0222). Don't add more.
    func isCodex(_ id: SessionID?) -> Bool { id.map { harness(of: $0) == .codex } ?? false }

    // MARK: Opening

    /// The agent a new Session runs with, until its first prompt. Remembered for the next one, like the mode (ADR 0156).
    func setDraftHarness(_ harness: Harness, for id: SessionID) {
        guard drafts[id] != nil, harness != self.harness(of: id) else { return }
        begin(id, with: harness)
        defaults.set(harness.rawValue, forKey: "newSessionHarness")
    }

    /// The agent picked last. Codex only while it's set up on this Mac.
    var newSessionHarness: Harness {
        let picked = defaults.string(forKey: "newSessionHarness").flatMap(Harness.init) ?? .claudeCode
        return picked == .codex && !offersCodex ? .claudeCode : picked
    }

    /// Codex has run on this Mac: it made its folder.
    var offersCodex: Bool { paths.codexHome.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// The Session whose transcript this file is; nil: not a transcript.
    func sessionID(ofFile url: URL) -> SessionID? {
        if let thread = CodexRollout.threadID(of: url) { return codex.threads[thread] ?? SessionID(thread) }
        guard url.pathExtension == "jsonl", url.lastPathComponent != "session_index.jsonl" else { return nil }
        return SessionID(url.deletingPathExtension().lastPathComponent)
    }

    /// Shows a Codex Session's file: a new one's once Codex made it, or the one a rewind moved it to. It's read first, so the
    /// conversation doesn't blink out.
    func showCodexFile(_ file: URL, of id: SessionID) async {
        if let swap = codexFileSwap, swap.file == file { return await swap.task.value }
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
            let cut = CodexRollout.inheritedLength(of: file)
            guard cut > 0 else { return }
            sideChatBranchOffsets = sideChatBranchOffsets.mapValues { min($0, cut - 1) }
            for (side, s) in startingSideChats where s.parent == id { startingSideChats[side]?.anchorRow = s.anchorRow.map { min($0, cut - 1) } }
        }
        codexFileSwap = (file, task)
        await task.value
        if codexFileSwap?.file == file { codexFileSwap = nil }
    }

    // MARK: Rewinding (ADR 0221)

    /// The turn a rewind to before `message` takes away first. Codex can't cut a turn in two, so nil, with the reason shown,
    /// for a message sent while one ran.
    func codexRewindTurn(_ message: String, in file: URL) async -> String? {
        let turns = await Task.detached(priority: .userInitiated) { try? TranscriptFileReader(fileURL: file).codexTurns() }.value ?? CodexTurns()
        if let turn = turns.turn(begunBy: message) { return turn.id }
        processStatus = turns.turn(ofLine: message) == nil
            ? "Couldn't rewind: the message's turn is unknown."
            : "Couldn't rewind to here: Codex rewinds whole turns, and you sent this message during one. Rewind to the message that started it."
        return nil
    }

    // MARK: Forking (ADR 0218)

    /// Codex forks between turns, so a fork keeps the whole turn `message` is in; without one, everything up to the last turn that
    /// is over. The turn is fixed here: the preview shows what the fork will have, whatever the parent does until then.
    func forkCodex(_ parent: SessionID, at message: String?, draft: String?, images: [ShownImage]) async {
        guard let cwd = cwd(of: parent), let file = transcriptURL(of: parent) else {
            processStatus = "Couldn't fork: the Session's transcript is unknown."
            return
        }
        let turns = await Task.detached(priority: .userInitiated) { try? TranscriptFileReader(fileURL: file).codexTurns() }.value ?? CodexTurns()
        // A turn without an end is only running if the Session is: its process may have died in it.
        let running = isTurnLive(parent) ? turns.turns.last.flatMap { $0.hasEnded ? nil : $0.id } : nil
        let kept: CodexTurns.Turn
        if let message {
            guard let (turn, isSplit) = turns.turn(ofLine: message) else { processStatus = "Couldn't fork: the message's turn is unknown."; return }
            guard turn.id != running else { processStatus = "Couldn't fork from here: wait for the turn to finish."; return }
            guard !isSplit else {
                processStatus = "Couldn't fork from here: Codex forks between turns, and you wrote again during this one."
                return
            }
            kept = turn
        } else {
            guard let last = turns.turns.last(where: { $0.id != running }) else { processStatus = "Couldn't fork: no turn has finished yet."; return }
            kept = last
        }
        let id = SessionLaunch.newSession().sessionID
        setHarness(.codex, of: id)
        codex.sessions[id, default: CodexSession()].forkTurn = kept.id
        driver(of: id).inherit(from: parent, to: id, as: .fork)
        openFork(id, of: parent, at: kept.lastLine, cwd: cwd)
        fillComposer(draft, images)
    }

    // MARK: Running

    func noteThread(_ thread: String, of id: SessionID) throws { try store.noteThread(thread, of: id, harness: .codex) }

    func transcriptMoved(to file: URL, of id: SessionID) async {
        await showCodexFile(file, of: id)
        if sideTranscript?.sessionID == id { loadSideTranscript() }
    }

    /// Codex's file names only the branch its thread started on, so the one checked out while it works is noted here: its
    /// pull requests are found by it (ADR 0217).
    func noteBranch(of id: SessionID) {
        guard let branch = cwd(of: id).flatMap(GitRepo.find(containing:))?.currentBranch else { return }
        try? store.noteBranch(branch, of: id)
    }

    /// Codex finished an item. A new Session's file appears with its first one, so the watcher starts here.
    func transcriptWritten(_ id: SessionID) {
        if let side = sideTranscript, side.sessionID == id { Task { await side.refresh() } }
        guard let t = transcript, t.sessionID == id, t.preview == nil else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}
