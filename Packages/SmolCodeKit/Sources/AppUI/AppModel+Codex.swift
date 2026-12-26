import AppCore
import AppKit
import Foundation
import Git
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

/// What the app knows about a Codex Session it opened or started, beside its row in the index (ADR 0213).
struct CodexSession {
    /// The rollout file; nil before the first prompt of a new Session.
    var file: URL?
    /// Codex's ID for it; nil until Codex has picked one.
    var threadID: String?
    /// A fork that hasn't started: the last of its parent's turns it keeps. Nil: all of them, a running one as far as it is.
    var forkTurn: String?
}

extension AppModel {
    /// Cheap enough for views, and enough for the selected Session and those run here. For any other: `harness(of:)`.
    func isCodex(_ id: SessionID?) -> Bool { id.map { codexSessions[$0] != nil } ?? false }

    func harness(of id: SessionID) -> Harness {
        if isCodex(id) { return .codex }
        return (try? store.session(id))??.harness ?? .claudeCode
    }

    /// "Claude" or "Codex", for texts about the Session's agent.
    func agentName(_ id: SessionID?) -> String { (isCodex(id) ? Harness.codex : .claudeCode).agentName }

    // MARK: Opening

    /// The agent a new Session runs with, until its first prompt. Remembered for the next one, like the mode (ADR 0156).
    func setDraftHarness(_ harness: Harness, for id: SessionID) {
        guard drafts[id] != nil, harness != self.harness(of: id) else { return }
        if harness == .codex { beginCodexDraft(id) } else { codexSessions[id] = nil }
        defaults.set(harness.rawValue, forKey: "newSessionHarness")
    }

    /// A new Session with Codex starts with what was picked last for Codex (ADR 0156, 0214).
    func beginCodexDraft(_ id: SessionID) {
        codexSessions[id] = CodexSession()
        if codexPicks[id] == nil { codexPicks[id] = newCodexPicks }
    }

    /// The agent picked last. Codex only while it's set up on this Mac.
    var newSessionHarness: Harness {
        let picked = defaults.string(forKey: "newSessionHarness").flatMap(Harness.init) ?? .claudeCode
        return picked == .codex && !offersCodex ? .claudeCode : picked
    }

    /// Codex has run on this Mac: it made its folder.
    var offersCodex: Bool { paths.codexHome.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// An indexed Codex Session is about to be shown.
    func noteCodex(_ record: SessionRecord) {
        guard record.harness == .codex else { return }
        codexSessions[record.sessionID, default: CodexSession()].file = codexFile(of: record)
        codexSessions[record.sessionID]?.threadID = record.threadId
        // Its nested Sessions show in its transcript, with their models (ADR 0216).
        for child in nested.children(of: record.sessionID).compactMap(\.child) where codexSessions[child] == nil {
            if let record = (try? store.session(child)) ?? nil { noteCodex(record) }
        }
    }

    /// An indexed Codex Session's file. After a rewind here the index names the old one for a moment: a thread's latest file has
    /// the highest ID.
    func codexFile(of record: SessionRecord) -> URL {
        guard let known = codexSessions[record.sessionID]?.file, CodexRollout.fileID(of: known) > CodexRollout.fileID(of: record.url),
              FileManager.default.fileExists(atPath: known.path) else { return record.url }
        return known
    }

    /// The Session whose transcript this file is; nil: not a transcript.
    func sessionID(ofFile url: URL) -> SessionID? {
        if let thread = CodexRollout.threadID(of: url) { return codexThreads[thread] ?? SessionID(thread) }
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
        codexSessions[id] = CodexSession(forkTurn: kept.id)
        codexPicks[id] = codexPicksToInherit(from: parent)
        openFork(id, of: parent, at: kept.lastLine, cwd: cwd)
        fillComposer(draft, images)
    }

    /// The parent's model and effort, like Claude's forks (ADR 0175); the mode is the last one picked, so never its Bypass.
    func codexPicksToInherit(from parent: SessionID) -> CodexPicks {
        let settings = codexTurnSettings(parent)
        return CodexPicks(mode: newCodexPicks.mode, model: settings.model, effort: settings.effort)
    }

    private func codexLaunch(_ id: SessionID, _ codex: CodexSession) throws -> SessionLaunch {
        if codex.threadID != nil { return pendingRewinds[id].map { .rewind(id, at: $0.anchor) } ?? .resume(id) }
        guard let parent = pendingForks[id]?.from else { return .new(id) }
        guard let thread = try codexSessions[parent]?.threadID ?? store.session(parent)?.threadId else {
            throw CodexError(method: "thread/fork", message: "the Session it's a fork of is unknown")
        }
        return .fork(id, from: SessionID(thread), at: codex.forkTurn)
    }

    // MARK: Running

    func sendToCodex(_ prompt: String, images: [PromptImage] = [], _ id: SessionID) async {
        let startsTurn = runtimes[id]?.isTurnActive != true
        if runtimes[id]?.runner.isProcessRunning != true {
            startingPrompts[id] = StartingPrompt(text: prompt, images: images.compactMap(ShownImage.pending))
        }
        do {
            let runtime = try await codexRuntime(id)
            startingPrompts[id] = nil
            let shown = transcript?.sessionID == id ? transcript : nil
            if startsTurn { shown?.notePromptSent() }
            // What nested Sessions did meanwhile goes along, hidden (ADR 0205).
            let (text, notes) = addingNotes(to: prompt, for: id)
            nested.noteTurns[id] = nil
            await runtime.send(text, images: images, shownAs: prompt, promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
            if runtime.failure == nil { nested.remove(notes) } else if startsTurn { shown?.notePromptSent(false) }
        } catch {
            startingPrompts[id] = nil
            processStatus = error is DraftCheckoutError ? "\(error)" : "Couldn't start Codex: \(error)"
            // Nothing was sent: it goes back to the composer, unless the user is somewhere else by now.
            guard selectedSessionID == id else { return }
            composerPrefill = prompt
            attachImages(images)
        }
    }

    /// The Session's running process, whichever its harness: for what the app itself sends (nested Sessions).
    func runtimeToSend(_ id: SessionID) async throws -> SessionRuntime {
        guard harness(of: id) == .codex else { return try await ensureRuntime(id) }
        // Not opened since the app started: only the index knows it.
        if !isCodex(id), let record = try store.session(id) { noteCodex(record) }
        return try await codexRuntime(id)
    }

    /// The Session's running `codex app-server`, started if needed.
    private func codexRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        let services = await readyServices()
        let launcher: any CodexLaunching
        if let codexLauncher { launcher = codexLauncher } else {
            guard let executable = CLIExecutable.locate("codex", environment: services.environment.values) else {
                throw CodexError(method: "PATH", message: "`codex` isn't installed or isn't on the PATH")
            }
            launcher = SupervisedCodexLauncher(supervisor: services.supervisor, executable: executable, environment: services.environment.values)
        }
        try await checkOutDraft(id)
        commitDraft(id)
        guard let codex = codexSessions[id], let folder = cwd(of: id) else {
            throw CodexError(method: "session_meta", message: "the Session's folder is unknown")
        }
        let runner = runtimes[id]?.runner as? CodexRunner ?? CodexRunner(
            launcher: launcher, lock: services.locks, threadID: codex.threadID)
        runner.turnSettings = { [weak self] in self?.codexTurnSettings(id) ?? CodexTurnSettings() }
        runner.appTools = { [weak self] in self?.appTools(for: id) ?? AppToolRegistry(servers: []) }
        let runtime = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: folder, runner: runner)
        runtime.onTranscriptWritten = { [weak self] in self?.codexWrote(id) }
        runtime.onResult = { [weak self] result in
            self?.noteCodexBranch(id)
            self?.pullRequests.turnEnded(id)
            self?.nestedTurnEnded(id, result)
            Task { await self?.settleNested() }
        }
        runtime.onSettled = { [weak self] exited in
            if exited { self?.nestedProcessEnded(id) }
            Task { await self?.settleNested() }
        }
        runtimes[id] = runtime
        try await services.pool.start(runner, codexLaunch(id, codex), cwd: folder)
        pendingRewinds[id] = nil  // before the new file shows: what it hides is a place in the old one
        if let thread = runner.threadID, thread != codex.threadID {
            // Before the file appears, so the index files it under this Session.
            try store.noteThread(thread, of: id, harness: .codex)
            codexThreads[thread] = id
            codexSessions[id]?.threadID = thread
        }
        if let file = runner.transcript {
            codexSessions[id]?.file = file
            await showCodexFile(file, of: id)
            if sideTranscript?.sessionID == id { loadSideTranscript() }
        }
        Task { [weak self] in
            guard let catalog = try? await runner.catalog() else { return }
            self?.storeCodexCatalog(catalog)
        }
        return runtime
    }

    /// Codex's file names only the branch its thread started on, so the one checked out while it works is noted here: its
    /// pull requests are found by it (ADR 0217).
    func noteCodexBranch(_ id: SessionID) {
        guard isCodex(id), let branch = cwd(of: id).flatMap(GitRepo.find(containing:))?.currentBranch else { return }
        try? store.noteBranch(branch, of: id)
    }

    /// Codex finished an item. A new Session's file appears with its first one, so the watcher starts here.
    private func codexWrote(_ id: SessionID) {
        if let side = sideTranscript, side.sessionID == id { Task { await side.refresh() } }
        guard let t = transcript, t.sessionID == id, t.preview == nil else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}
