import AppCore
import Foundation
import Layouts
import ReadModel
import SwiftUI

/// A shell command typed after `!` in the composer (ADR 0068). It runs without the model; when it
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
    /// Its shell is being spawned, or was: until then there's nothing to stop.
    @ObservationIgnored var hasSpawned = false
    @ObservationIgnored var stopWanted = false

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

    /// `/var/x` and `/private/var/x` are one folder.
    static func isSame(_ a: String, _ b: String) -> Bool { (a as NSString).standardizingPath == (b as NSString).standardizingPath }

    static func isInside(_ path: String, _ root: String) -> Bool {
        let p = (path as NSString).standardizingPath, r = (root as NSString).standardizingPath
        return p == r || relative(p, to: r) != nil
    }

    static func quoted(_ s: String) -> String {
        s.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) } ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
    /// When it started (ticks while running) and how long it took (ADR 0068).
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
