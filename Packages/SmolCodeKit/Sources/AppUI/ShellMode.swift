import AppCore
import AppKit
import Foundation
import Layouts
import Processes
import ReadModel
import Runners
import SwiftUI

/// A shell command typed after `!` in the composer (ADR 0068, 0070). It runs without the model; when it
/// finishes, its output waits, attached, for the next prompt, which carries it to the model in the TUI's tags.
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
    /// Where it ran, and the Session's folder (the shell's home base).
    let folder: String
    let root: String
    var stdout = ""
    var stderr = ""
    var state: State = .running
    let startedAt = Date()
    var endedAt: Date?
    /// Set when a `cd` left the Session's folder: the next command starts back in it.
    var note: String?
    @ObservationIgnored var processID: SessionID?

    /// Output kept in the app at most; the rest is dropped.
    static let displayLimit = 1_000_000

    init(command: String, folder: String, root: String) {
        self.command = command
        self.folder = folder
        self.root = root
    }

    var isRunning: Bool { state == .running }
    /// Finished commands ride along with the next prompt.
    var isAttachable: Bool { if case .finished = state { true } else { false } }
    var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }

    /// Where it ran relative to the Session's folder ("web/src"), nil when in the folder itself.
    var relativeFolder: String? { ShellPaths.relative(folder, to: root) }

    /// The command as the model sees it: prefixed with `cd <dir> &&` when it ran in a subfolder.
    var run: ShellRun {
        let code: Int32? = if case .finished(let c) = state { c } else { nil }
        let shown = relativeFolder.map { "cd \(ShellPaths.quoted($0)) && \(command)" } ?? command
        return ShellRun(command: shown, stdout: ShellBlocks.stripANSI(stdout).trimmingCharacters(in: .newlines),
                        stderr: ShellBlocks.stripANSI(stderr).trimmingCharacters(in: .newlines), exitCode: code)
    }

    var snapshot: ShellSnapshot {
        let why: String? = if case .notRun(let w) = state { w } else { note }
        let canRun: Bool = if case .notRun = state { false } else { true }
        return ShellSnapshot(id: id, run: run, running: isRunning, note: why, startedAt: startedAt, duration: duration,
                             canRun: canRun)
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
    let startedAt: Date
    let duration: TimeInterval?
    /// False for a command that was turned away (re-running it would be turned away again).
    let canRun: Bool
}

enum ShellPaths {
    /// `path` relative to `root`, nil when it is `root`; also nil when outside it.
    static func relative(_ path: String, to root: String) -> String? {
        let p = (path as NSString).standardizingPath, r = (root as NSString).standardizingPath
        guard p != r, p.hasPrefix(r.hasSuffix("/") ? r : r + "/") else { return nil }
        return String(p.dropFirst(r.count + (r.hasSuffix("/") ? 0 : 1)))
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        let p = (path as NSString).standardizingPath, r = (root as NSString).standardizingPath
        return p == r || relative(p, to: r) != nil
    }

    static func quoted(_ s: String) -> String {
        s.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) } ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension AppModel {
    /// The Session's folder: its own, or the one chosen for a new Session.
    func shellFolder(_ id: SessionID) -> String? {
        selectedSession.flatMap { $0.sessionID == id ? $0.cwd : nil } ?? drafts[id]?.folder?.path ?? newSessions[id]?.path
    }

    /// Where the next `!` command runs: where the last `cd` left it, inside the Session's folder (ADR 0070).
    func shellWorkingFolder(_ id: SessionID) -> String? {
        guard let root = shellFolder(id) else { return nil }
        if let cwd = shellCwd[id], ShellPaths.isInside(cwd, (root as NSString).resolvingSymlinksInPath),
           FileManager.default.fileExists(atPath: cwd) { return cwd }
        return root
    }

    /// Runs `command` for the selected Session (ADR 0068). Spawns only the shell, never `claude`.
    func runShell(_ command: String) {
        guard let id = selectedSessionID else { return }
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        rememberShell(command)
        startShell(command, session: id, replacing: nil)
    }

    /// Runs a command again where the Session's shell is now; it takes the old one's place (ADR 0070).
    func rerunShell(_ id: UUID) {
        guard let old = shellCommand(id), !old.isRunning, let session = session(ofShell: id) else { return }
        startShell(old.command, session: session, replacing: id)
    }

    /// Runs a command from an earlier message again (its card in the transcript).
    func rerunShell(command: String) {
        guard let id = selectedSessionID, !command.isEmpty else { return }
        startShell(command, session: id, replacing: nil)
    }

    /// Sends a failed command to Claude with a question (ADR 0070). Other finished commands go along too, as
    /// they would with any message.
    func askAboutShell(_ id: UUID) async {
        guard shellCommand(id)?.isAttachable == true else { return }
        await sendTyped("This failed. Why?")
    }

    private func startShell(_ command: String, session id: SessionID, replacing: UUID?) {
        let root = shellFolder(id)
        let folder = shellWorkingFolder(id)
        let shell = ShellCommand(command: command, folder: folder ?? "",
                                 root: root.map { ($0 as NSString).resolvingSymlinksInPath } ?? "")
        var list = shellCommands[id] ?? []
        if let replacing, let i = list.firstIndex(where: { $0.id == replacing }) { list[i] = shell } else { list.append(shell) }
        shellCommands[id] = list
        if let why = ShellCommandRunner.needsTerminal(command) { shell.state = .notRun(why); return }
        guard let folder, let root else { shell.state = .notRun("Choose a folder for this Session first."); return }
        let processID = ShellCommandRunner.processID()
        shell.processID = processID
        let pwdFile = FileManager.default.temporaryDirectory.appending(path: "shell-pwd-\(processID.rawValue)")
        Task {
            do {
                let services = await readyServices()
                let events = try await ShellCommandRunner.start(command, cwd: URL(fileURLWithPath: folder), id: processID,
                                                                supervisor: services.supervisor,
                                                                environment: services.environment.values,
                                                                loginShell: LoginShellEnvironment.needsShellPATH(services.environment.values), pwdFile: pwdFile)
                for await event in events {
                    switch event {
                    case .stdout(let s): shell.append(s, error: false)
                    case .stderr(let s): shell.append(s, error: true)
                    case .exited(let status):
                        shell.endedAt = Date()
                        if case .exited(let code) = status { shell.state = .finished(exitCode: code) }
                        else { shell.state = .finished(exitCode: nil) }
                    }
                }
                if shell.isRunning { shell.endedAt = Date(); shell.state = .finished(exitCode: nil) }
            } catch {
                shell.state = .notRun("Couldn't start the shell: \(error)")
                return
            }
            moveShell(id, after: pwdFile, root: root, command: shell)
            // A long command finishing while you're elsewhere plays the "finished" sound, if one is chosen.
            if (shell.duration ?? 0) >= Self.longShellCommand, NSApp?.isActive != true,
               Bundle.main.bundleIdentifier != nil {
                soundPlayer.play(.finished)
            }
        }
    }

    /// Commands running longer than this play the "finished" sound when they end in the background.
    static let longShellCommand: TimeInterval = 10

    /// Follows a `cd`: the next command starts where this one ended, unless that's outside the Session's
    /// folder (then it starts in the folder again, and the card says so).
    private func moveShell(_ id: SessionID, after pwdFile: URL, root: String, command: ShellCommand) {
        defer { try? FileManager.default.removeItem(at: pwdFile) }
        guard let ended = try? String(contentsOf: pwdFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !ended.isEmpty else { return }
        let realRoot = (root as NSString).resolvingSymlinksInPath
        if ShellPaths.isInside(ended, realRoot) {
            shellCwd[id] = ended == realRoot ? nil : ended
        } else {
            shellCwd[id] = nil
            command.note = "That left the Session's folder; the next command starts in \(URL(fileURLWithPath: root).lastPathComponent) again."
        }
    }

    private func rememberShell(_ command: String) {
        shellHistory.removeAll { $0 == command }
        shellHistory.append(command)
        if shellHistory.count > 200 { shellHistory.removeFirst(shellHistory.count - 200) }
        defaults.set(shellHistory, forKey: "shellHistory")
    }

    private func session(ofShell id: UUID) -> SessionID? {
        shellCommands.first { $0.value.contains { $0.id == id } }?.key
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
    /// When it started (ticks while running) and how long it took (ADR 0070).
    var startedAt: Date? = nil
    var duration: TimeInterval? = nil
    var onRerun: (() -> Void)? = nil
    /// A failed, attached command: send it to Claude with a question.
    var onAsk: (() -> Void)? = nil
    var agent = Harness.claudeCode.agentName
    @Environment(\.theme) private var theme

    static let previewLines = 15

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                Text("$").foregroundStyle(.textTertiary)
                Text(run.command.isEmpty ? "shell output" : run.command).lineLimit(3).textSelection(.enabled)
                Spacer(minLength: 8)
                status
            }
            .font(.uiMono(size: theme.type.code))
            if let note {
                Label(note, systemImage: "terminal").font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
            if !output.isEmpty {
                let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
                let long = lines.count > Self.previewLines
                let shown = !long || expanded ? output
                    : (running ? lines.suffix(Self.previewLines) : lines.prefix(Self.previewLines)).joined(separator: "\n")
                Text(shown)
                    .font(.uiMono(size: theme.type.code - 1))
                    .foregroundStyle(.textSecondary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if long, let toggle, !running {
                    Button(expanded ? "Show less" : "Show all \(lines.count) lines", action: toggle)
                        .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.textSecondary)
                }
            }
            if let onAsk, run.failed, !running {
                Button("Ask \(agent) why it failed", systemImage: "questionmark.bubble", action: onAsk)
                    .buttonStyle(.wash).controlSize(.small)
                    .help("Send this output to \(agent) with “This failed. Why?”")
            }
        }
        .padding(theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.medium, tint: run.failed ? .red : nil, opacity: 0.05)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shell command \(run.command)")
    }

    /// "0.4s", "12s", "3m 05s", "2h 05m".
    static func elapsed(_ t: TimeInterval) -> String {
        if t < 10 { return String(format: "%.1fs", max(t, 0)) }
        if t < 60 { return "\(Int(t))s" }
        if t >= 3600 { return String(format: "%dh %02dm", Int(t) / 3600, Int(t) / 60 % 60) }
        return String(format: "%dm %02ds", Int(t) / 60, Int(t) % 60)
    }

    private var output: String {
        [run.stdout, run.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: theme.spacing.s) {
            if running, let startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.elapsed(context.date.timeIntervalSince(startedAt)))
                        .font(.ui(.caption)).monospacedDigit().foregroundStyle(.textTertiary)
                }
            }
            if running {
                ProgressView().controlSize(.mini)
                if let onStop {
                    Button("Stop", action: onStop).buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.textSecondary)
                        .help("Stop this command")
                }
            } else if let code = run.exitCode, code != 0 {
                Label("exit \(code)" + (duration.map { " · " + Self.elapsed($0) } ?? ""), systemImage: "xmark.octagon.fill")
                    .labelStyle(TintedIconLabelStyle(tint: .red)).font(.ui(.caption))
            } else if let duration {
                Text(Self.elapsed(duration)).font(.ui(.caption)).monospacedDigit().foregroundStyle(.textTertiary)
            }
            if let onRerun, !running {
                Button(action: onRerun) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(.textSecondary)
                    .help("Run again").accessibilityLabel("Run \(run.command) again")
            }
            if attached, !running, note == nil {
                Text("goes with your next message").font(.ui(.caption)).foregroundStyle(.textTertiary)
            }
            if let onRemove {
                DismissButton(action: onRemove).help(note == nil && !running ? "Don't send this to \(agent)" : "Remove")
            }
        }
    }
}
