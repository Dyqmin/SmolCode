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
        codexSessions[record.sessionID, default: CodexSession()].file = record.url
        codexSessions[record.sessionID]?.threadID = record.threadId
        // Its nested Sessions show in its transcript, with their models (ADR 0216).
        for child in nested.children(of: record.sessionID).compactMap(\.child) where codexSessions[child] == nil {
            if let record = (try? store.session(child)) ?? nil { noteCodex(record) }
        }
    }

    /// The Session whose transcript this file is; nil: not a transcript.
    func sessionID(ofFile url: URL) -> SessionID? {
        if let thread = CodexRollout.threadID(of: url) { return codexThreads[thread] ?? SessionID(thread) }
        guard url.pathExtension == "jsonl", url.lastPathComponent != "session_index.jsonl" else { return nil }
        return SessionID(url.deletingPathExtension().lastPathComponent)
    }

    /// Shows a Codex Session's file: a new one's once Codex made it, or the one it moved to.
    func showCodexFile(_ file: URL, of id: SessionID) {
        guard let t = transcript, t.sessionID == id, t.fileURL.resolvingSymlinksInPath() != file.resolvingSymlinksInPath() else { return }
        t.stopWatching()
        let next = TranscriptModel(sessionID: id, fileURL: file)
        next.forkOrigin = t.forkOrigin
        next.forkParentTitle = t.forkParentTitle
        transcript = next
        Task { await next.refresh() }
        next.startWatching()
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
        try await services.pool.start(runner, codex.threadID == nil ? .new(id) : .resume(id), cwd: folder)
        if let thread = runner.threadID, thread != codex.threadID {
            // Before the file appears, so the index files it under this Session.
            try store.noteThread(thread, of: id, harness: .codex)
            codexThreads[thread] = id
            codexSessions[id]?.threadID = thread
        }
        if let file = runner.transcript {
            codexSessions[id]?.file = file
            showCodexFile(file, of: id)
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
        guard let t = transcript, t.sessionID == id else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}
