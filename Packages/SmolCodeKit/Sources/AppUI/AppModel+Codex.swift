import AppCore
import AppKit
import Foundation
import Layouts
import ReadModel
import Runners
import SwiftUI

/// One Codex Session (the Codex trial, roadmap): opened from its rollout file, or started here. Not in the index or the
/// sidebar, and forgotten when the app quits; the file stays with Codex.
struct CodexSession {
    var folder: URL?
    /// The rollout file; nil before the first prompt of a new Session.
    var file: URL?
    /// Codex's ID for it; nil until Codex has picked one.
    var threadID: String?
    /// A prompt that couldn't be sent because Codex didn't start.
    struct Unsent: Equatable { var prompt: String; var reason: String }
    var unsent: Unsent?
}

extension AppModel {
    func isCodex(_ id: SessionID?) -> Bool { id.map { codexSessions[$0] != nil } ?? false }

    // MARK: Opening

    func openCodexTranscript(_ url: URL) {
        guard TranscriptFormat.of(url) == .codex else {
            processStatus = "Not a Codex transcript: \(url.lastPathComponent)"
            return
        }
        // `rollout-<time>-<thread ID>`: the first line says the same, with the folder.
        let head = try? TranscriptFileReader(fileURL: url).readMetadata(from: 0, upTo: nil, stopAfter: { _ in true }).items.first
        let thread = head?.sessionID ?? String(url.deletingPathExtension().lastPathComponent.suffix(36))
        // A Session started here runs under the app's ID, not the thread's.
        let id = codexSessions.first { $0.value.threadID == thread }?.key ?? SessionID(thread)
        if codexSessions[id] == nil {
            codexSessions[id] = CodexSession(folder: head?.cwd.map { URL(fileURLWithPath: $0) }, file: url, threadID: thread)
        }
        select(id)
    }

    func chooseCodexTranscript() {
        let panel = NSOpenPanel()
        panel.message = "Choose a Codex Session (rollout-….jsonl)"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/sessions")
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url { openCodexTranscript(url) }
    }

    func newCodexSession(in folder: URL) {
        let id = SessionID(UUID().uuidString.lowercased())
        codexSessions[id] = CodexSession(folder: folder)
        select(id)
    }

    func chooseCodexFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder Codex works in"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { newCodexSession(in: url) }
    }

    /// Shows the Session's file, or an empty transcript until it has one.
    func showCodexTranscript(_ codex: CodexSession, _ id: SessionID) {
        let t = TranscriptModel(sessionID: id, fileURL: codex.file ?? URL(fileURLWithPath: "/dev/null/rollout-none.jsonl"))
        transcript = t
        guard codex.file != nil else { return }
        Task { await t.refresh() }
        t.startWatching()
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
            processStatus = "Couldn't start Codex: \(error)"
            codexSessions[id]?.unsent = CodexSession.Unsent(prompt: prompt, reason: "Couldn't start Codex: \(error)")
        }
    }

    /// The Session's running `codex app-server`, started if needed.
    private func codexRuntime(_ id: SessionID) async throws -> SessionRuntime {
        if let rt = runtimes[id], rt.runner.isProcessRunning { return rt }
        let services = await readyServices()
        guard let executable = CLIExecutable.locate("codex", environment: services.environment.values) else {
            throw CodexError(method: "PATH", message: "`codex` isn't installed or isn't on the PATH")
        }
        guard let codex = codexSessions[id], let folder = codex.folder else {
            throw CodexError(method: "session_meta", message: "the Session's folder is unknown")
        }
        let runner = runtimes[id]?.runner as? CodexRunner ?? CodexRunner(
            launcher: SupervisedCodexLauncher(supervisor: services.supervisor, executable: executable, environment: services.environment.values),
            lock: services.locks, threadID: codex.threadID)
        let runtime = runtimes[id] ?? SessionRuntime(sessionID: id, cwd: folder, runner: runner)
        runtime.onTranscriptWritten = { [weak self] in self?.codexWrote(id) }
        runtimes[id] = runtime
        try await services.pool.start(runner, codex.threadID == nil ? .new(id) : .resume(id), cwd: folder)
        codexSessions[id]?.threadID = runner.threadID
        if let file = runner.transcript, codexSessions[id]?.file != file {
            codexSessions[id]?.file = file
            if selectedSessionID == id, let known = codexSessions[id] { showCodexTranscript(known, id) }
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

/// The trial's composer: text only. Models, modes, commands and images come with the real one.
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
            if let folder = model.codexSessions[id]?.folder {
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
        Task { await model.send(prompt) }
    }
}
