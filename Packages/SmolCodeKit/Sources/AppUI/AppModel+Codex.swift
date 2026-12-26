import AppCore
import AppKit
import Foundation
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
    /// A prompt that couldn't be sent because Codex didn't start.
    struct Unsent: Equatable { var prompt: String; var reason: String }
    var unsent: Unsent?
}

extension AppModel {
    /// Cheap enough for views, and enough for the selected Session and those run here. For any other: `harness(of:)`.
    func isCodex(_ id: SessionID?) -> Bool { id.map { codexSessions[$0] != nil } ?? false }

    func harness(of id: SessionID) -> Harness {
        if isCodex(id) { return .codex }
        return (try? store.session(id))??.harness ?? .claudeCode
    }

    // MARK: Opening

    /// The agent a new Session runs with, until its first prompt. Remembered for the next one, like the mode (ADR 0156).
    func setDraftHarness(_ harness: Harness, for id: SessionID) {
        guard drafts[id] != nil, harness != self.harness(of: id) else { return }
        codexSessions[id] = harness == .codex ? CodexSession() : nil
        defaults.set(harness.rawValue, forKey: "newSessionHarness")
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

    func sendToCodex(_ prompt: String, _ id: SessionID) async {
        let startsTurn = runtimes[id]?.isTurnActive != true
        if runtimes[id]?.runner.isProcessRunning != true {
            startingPrompts[id] = StartingPrompt(text: prompt, images: [])
        }
        do {
            let runtime = try await codexRuntime(id)
            startingPrompts[id] = nil
            let shown = transcript?.sessionID == id ? transcript : nil
            if startsTurn { shown?.notePromptSent() }
            await runtime.send(prompt, promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
            if startsTurn, runtime.failure != nil { shown?.notePromptSent(false) }
        } catch {
            startingPrompts[id] = nil
            let reason = error is DraftCheckoutError ? "\(error)" : "Couldn't start Codex: \(error)"
            codexSessions[id]?.unsent = CodexSession.Unsent(prompt: prompt, reason: reason)
        }
    }

    /// The Session's running `codex app-server`, started if needed.
    private func codexRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        let services = await readyServices()
        guard let executable = CLIExecutable.locate("codex", environment: services.environment.values) else {
            throw CodexError(method: "PATH", message: "`codex` isn't installed or isn't on the PATH")
        }
        try await checkOutDraft(id)
        commitDraft(id)
        guard let codex = codexSessions[id], let folder = cwd(of: id) else {
            throw CodexError(method: "session_meta", message: "the Session's folder is unknown")
        }
        let runner = runtimes[id]?.runner as? CodexRunner ?? CodexRunner(
            launcher: SupervisedCodexLauncher(supervisor: services.supervisor, executable: executable, environment: services.environment.values),
            lock: services.locks, threadID: codex.threadID)
        let runtime = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: folder, runner: runner)
        runtime.onTranscriptWritten = { [weak self] in self?.codexWrote(id) }
        runtime.onResult = { [weak self] _ in self?.pullRequests.turnEnded(id) }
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
        return runtime
    }

    /// Codex finished an item. A new Session's file appears with its first one, so the watcher starts here.
    private func codexWrote(_ id: SessionID) {
        guard let t = transcript, t.sessionID == id else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}

/// Codex's composer for now: text only. Models, modes, commands and images come with the real one (roadmap).
struct CodexComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let active = model.runtime(for: id)?.isTurnActive == true || model.startingPrompts[id] != nil
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            if let unsent = model.codexSessions[id]?.unsent {
                Label(unsent.reason, systemImage: "exclamationmark.triangle").font(.ui(.callout)).foregroundStyle(.textSecondary)
            }
            HStack(alignment: .bottom, spacing: theme.spacing.s) {
                TextField("Codex message", text: $text, prompt: Text(active ? "Codex is working… ⌘. stops" : "Message Codex"), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...10).focused($focused)
                    .onSubmit(send)
                if active {
                    Button("Stop", systemImage: "stop.fill") { Task { await model.interrupt() } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("Stop Codex (⌘.)")
                } else {
                    Button("Send", systemImage: "arrow.up") { send() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("Send (↩)").disabled(isEmpty)
                }
            }
            if model.drafts[id] == nil, let folder = model.cwd(of: id) {
                Text("Codex · \(folder.lastPathComponent) · asks before leaving the folder").font(.ui(.caption)).foregroundStyle(.textTertiary)
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .floatingGlass(theme)
        .onAppear { focused = true }
        .onChange(of: model.codexSessions[id]?.unsent) { _, unsent in
            if let unsent, isEmpty { text = unsent.prompt }  // nothing was sent: the prompt comes back
        }
    }

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard !isEmpty else { return }
        let prompt = text
        text = ""
        model.codexSessions[id]?.unsent = nil
        if model.drafts[id]?.worktree == true { model.drafts[id]?.task = prompt }  // the worktree is named after it
        Task { await model.send(prompt) }
    }
}
