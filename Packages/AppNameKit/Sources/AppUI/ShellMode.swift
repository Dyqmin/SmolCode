import AppCore
import Foundation
import Layouts
import Processes
import ReadModel
import Runners
import SwiftUI

/// A shell command typed after `!` in the composer (ADR 0068). It runs without the model; when it finishes,
/// its output waits, attached, for the next prompt, which carries it to the model in the TUI's own tags.
@MainActor @Observable
final class ShellCommand: Identifiable {
    enum State: Equatable {
        case running
        case finished(exitCode: Int32?)
        /// Not run: why (it needs a terminal, no folder, the spawn failed).
        case notRun(String)
    }

    let id = UUID()
    let command: String
    let folder: String
    var stdout = ""
    var stderr = ""
    var state: State = .running
    @ObservationIgnored var processID: SessionID?

    /// Output kept in the app at most; the start stays, the rest is noted as cut.
    static let displayLimit = 1_000_000

    init(command: String, folder: String) {
        self.command = command
        self.folder = folder
    }

    var isRunning: Bool { state == .running }
    /// Finished commands ride along with the next prompt.
    var isAttachable: Bool { if case .finished = state { true } else { false } }

    var run: ShellRun {
        let code: Int32? = if case .finished(let c) = state { c } else { nil }
        return ShellRun(command: command, stdout: ShellBlocks.stripANSI(stdout).trimmingCharacters(in: .newlines),
                        stderr: ShellBlocks.stripANSI(stderr).trimmingCharacters(in: .newlines), exitCode: code)
    }

    var snapshot: ShellSnapshot {
        let note: String? = if case .notRun(let why) = state { why } else { nil }
        return ShellSnapshot(id: id, run: run, running: isRunning, note: note)
    }

    func append(_ text: String, error: Bool) {
        if error {
            guard stderr.count < Self.displayLimit else { return }
            stderr += text
        } else {
            guard stdout.count < Self.displayLimit else { return }
            stdout += text
        }
    }
}

/// A value copy of a command for the transcript's tail (rows re-measure when it changes).
struct ShellSnapshot: Equatable, Identifiable {
    let id: UUID
    let run: ShellRun
    let running: Bool
    let note: String?
}

extension AppModel {
    /// The folder a `!` command runs in: the Session's, or the folder chosen for a new one.
    func shellFolder(_ id: SessionID) -> String? {
        selectedSession.flatMap { $0.sessionID == id ? $0.cwd : nil } ?? drafts[id]?.folder?.path ?? newSessions[id]?.path
    }

    /// Runs `command` for the selected Session (ADR 0068). Spawns only the shell, never `claude`.
    func runShell(_ command: String) {
        guard let id = selectedSessionID else { return }
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        let folder = shellFolder(id)
        let shell = ShellCommand(command: command, folder: folder ?? "")
        shellCommands[id, default: []].append(shell)
        if let why = ShellCommandRunner.needsTerminal(command) { shell.state = .notRun(why); return }
        guard let folder else { shell.state = .notRun("Choose a folder for this Session first."); return }
        let processID = ShellCommandRunner.processID()
        shell.processID = processID
        let supervisor = services.supervisor
        Task {
            do {
                let events = try await ShellCommandRunner.start(command, cwd: URL(fileURLWithPath: folder), id: processID,
                                                                supervisor: supervisor)
                for await event in events {
                    switch event {
                    case .stdout(let s): shell.append(s, error: false)
                    case .stderr(let s): shell.append(s, error: true)
                    case .exited(let status):
                        if case .exited(let code) = status { shell.state = .finished(exitCode: code) }
                        else { shell.state = .finished(exitCode: nil) }
                    }
                }
                if shell.isRunning { shell.state = .finished(exitCode: nil) }
            } catch {
                shell.state = .notRun("Couldn't start the shell: \(error)")
            }
        }
    }

    /// Stops a running command and everything it started (its process group).
    func stopShell(_ id: UUID) {
        guard let shell = shellCommand(id), shell.isRunning, let pid = shell.processID else { return }
        let supervisor = services.supervisor
        Task { await supervisor.stop(pid) }
    }

    /// Drops a command: it won't go with the next prompt (a running one is stopped).
    func removeShell(_ id: UUID) {
        stopShell(id)
        for (session, list) in shellCommands { shellCommands[session] = list.filter { $0.id != id } }
    }

    func shellCommand(_ id: UUID) -> ShellCommand? {
        shellCommands.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// The selected Session's commands that will go with the next prompt.
    var attachedShell: [ShellCommand] {
        selectedSessionID.map { (shellCommands[$0] ?? []).filter(\.isAttachable) } ?? []
    }

    /// The prompt with the finished commands in front; they leave the pending list (running ones stay for the
    /// next prompt; ones that didn't run are dropped).
    func takingShell(into prompt: String) -> String {
        guard let id = selectedSessionID, let list = shellCommands[id], !list.isEmpty else { return prompt }
        let attached = list.filter(\.isAttachable)
        shellCommands[id] = list.filter(\.isRunning)
        return ShellBlocks.prompt(prompt, after: attached.map(\.run))
    }
}

/// One shell command and its output: `$ command`, then the output in a wash card (last lines while it runs,
/// first lines when long, all of it when expanded).
struct ShellRunView: View {
    let run: ShellRun
    var running = false
    var note: String? = nil
    /// Waiting to go with the next prompt (the composer's tail).
    var attached = false
    var expanded = false
    var toggle: (() -> Void)? = nil
    var onStop: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil
    @Environment(\.theme) private var theme

    static let previewLines = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("$").foregroundStyle(.tertiary)
                Text(run.command.isEmpty ? "shell output" : run.command).lineLimit(3).textSelection(.enabled)
                Spacer(minLength: 8)
                status
            }
            .font(.system(size: theme.type.code, design: .monospaced))
            if let note {
                Label(note, systemImage: "terminal").font(.caption).foregroundStyle(.secondary)
            } else if !output.isEmpty {
                let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
                let long = lines.count > Self.previewLines
                let shown = !long || expanded ? output
                    : (running ? lines.suffix(Self.previewLines) : lines.prefix(Self.previewLines)).joined(separator: "\n")
                Text(shown)
                    .font(.system(size: theme.type.code - 1, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if long, let toggle, !running {
                    Button(expanded ? "Show less" : "Show all \(lines.count) lines", action: toggle)
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.medium, tint: run.failed ? .red : nil, opacity: 0.05)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shell command \(run.command)")
    }

    private var output: String {
        [run.stdout, run.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 6) {
            if running {
                ProgressView().controlSize(.mini)
                if let onStop {
                    Button("Stop", action: onStop).buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        .help("Stop this command")
                }
            } else if let code = run.exitCode, code != 0 {
                Label("exit \(code)", systemImage: "xmark.octagon.fill").labelStyle(TintedIconLabelStyle(tint: .red))
                    .font(.caption)
            }
            if attached, !running, note == nil {
                Text("goes with your next message").font(.caption).foregroundStyle(.tertiary)
            }
            if let onRemove {
                DismissButton(action: onRemove).help(note == nil && !running ? "Don't send this to Claude" : "Remove")
            }
        }
    }
}
