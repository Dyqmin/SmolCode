import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// Commands the agent left running after its turn (ADR 0225): what the app does with them.
extension AppModel {
    func stopCommand(_ command: String, in id: SessionID) async {
        guard let rt = runtimes[id], rt.runner.isProcessRunning else { return }
        do { try await rt.runner.stopCommand(command) } catch {
            processStatus = "Couldn't stop the command: \(error)"
        }
    }

    func stopAllCommands(in id: SessionID) async {
        for command in runtimes[id]?.runningCommands ?? [] where !command.isStopping {
            Task { await stopCommand(command.id, in: id) }
        }
    }

    /// Its harness tells the agent little (codex-facts), and nothing of a command the user stopped: it hears it with the next message, or
    /// at once while it works towards a goal (ADR 0230).
    func commandEnded(_ command: RunningCommand, _ end: CommandEnd, in id: SessionID) {
        note([CommandNotes.line(command, end)], for: id)
        Task { await tellGoalOfCommands(id) }
        // Its Session may have been all that kept a nested one waiting for a slot.
        Task { await settleNested() }
    }

    /// A goal may go on for hours without a message to take the notes along, so they join its turn. Between two turns they wait
    /// for the next one's start; they never start a turn.
    func tellGoalOfCommands(_ id: SessionID) async {
        guard goals[id]?.state == .running, let rt = runtimes[id], tellingGoals.insert(id).inserted else { return }
        defer { tellingGoals.remove(id) }
        while goals[id]?.state == .running, let notes = commandNotes[id.rawValue], !notes.isEmpty {
            guard (try? await rt.runner.tellRunningTurn(CommandNotes.reminder(notes))) == true else { return }
            commandNotesDelivered(notes.count, to: id)
        }
    }

    /// Before the app stops a Session's process: what ends with it, noted now, as the Session may not be followed until the end.
    func noteCommandsEnding(in id: SessionID) {
        note(runtimes[id]?.takeRunningCommands().map { CommandNotes.line($0, .processEnded) } ?? [], for: id)
    }

    private func note(_ lines: [String], for id: SessionID) {
        guard !lines.isEmpty else { return }
        commandNotes[id.rawValue] = ((commandNotes[id.rawValue] ?? []) + lines).suffix(CommandNotes.limit)
    }

    /// The message with what became of the commands in front, hidden; `count`: how many notes that took. A `/command` has to
    /// come first, so it goes alone.
    func addingCommandNotes(to prompt: String, for id: SessionID) -> (text: String, count: Int) {
        guard let notes = commandNotes[id.rawValue], !notes.isEmpty, !prompt.hasPrefix("/") else { return (prompt, 0) }
        return (CommandNotes.reminder(notes) + prompt, notes.count)
    }

    func commandNotesDelivered(_ count: Int, to id: SessionID) {
        guard count > 0 else { return }
        let left = Array((commandNotes[id.rawValue] ?? []).dropFirst(count))
        commandNotes[id.rawValue] = left.isEmpty ? nil : left
    }

    /// Codex writes a command the app had stopped as failed, with whatever exit code the signal left (codex-facts): only the app knows.
    /// Kept over a restart, the latest ones.
    func noteStopped(command: String, _ stopped: Bool, in id: SessionID) {
        let key = id.rawValue + "|" + command
        let others = stoppedCommands.filter { $0 != key }
        defaults.set(Array((stopped ? others + [key] : others).suffix(CommandNotes.stoppedLimit)), forKey: "stoppedCommands")
    }

    func wasStopped(command: String, in id: SessionID) -> Bool { stoppedCommands.contains(id.rawValue + "|" + command) }

    private var stoppedCommands: [String] { defaults.stringArray(forKey: "stoppedCommands") ?? [] }

    /// Kept over a restart: quitting ends the commands too.
    private var commandNotes: [String: [String]] {
        get { (defaults.dictionary(forKey: "commandNotes") as? [String: [String]]) ?? [:] }
        set { defaults.set(newValue, forKey: "commandNotes") }
    }
}

enum CommandNotes {
    static let limit = 20
    static let stoppedLimit = 500

    static func line(_ command: RunningCommand, _ end: CommandEnd) -> String {
        let text = command.command.split(whereSeparator: \.isNewline).joined(separator: " ")
        let what = switch end {
        case .exited(let code?): "ended by itself, exit code \(code)"
        case .exited(nil): "is over"
        case .stoppedByUser: "was stopped by the user"
        case .processEnded: "ended together with the process it belonged to"
        }
        return "- `\(text.count > 300 ? text.prefix(300) + "…" : text)`\(command.bySubagent ? " (a subagent’s)" : "") \(what)."
    }

    static func reminder(_ notes: [String]) -> String {
        NestedSessions.reminder("Commands left running after an earlier turn that don’t run any more:\n" + notes.joined(separator: "\n"))
    }
}

/// "2 running" under the field, only while commands outlive their turn; a click lists them.
struct RunningCommandsButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let commands = model.runtimes[id]?.runningCommands ?? []
        if !commands.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                    Image(systemName: "terminal")
                    Text("\(commands.count) running").monospacedDigit()
                }
            }
            .buttonStyle(ControlPillStyle(on: open))
            .fixedSize()
            .help("Commands \(model.agentName(id)) left running")
            .accessibilityLabel(commands.count == 1 ? "1 command still running" : "\(commands.count) commands still running")
            .popover(isPresented: $open, arrowEdge: .top) {
                RunningCommandsList(id: id).themedPresentation(theme)
            }
        }
    }
}

private struct RunningCommandsList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    /// More than this many scroll. Up to it the list has its own height, so the popover grows as output comes.
    static let unscrolled = 3
    static let maxHeight: CGFloat = 360

    var body: some View {
        let commands = model.runtimes[id]?.runningCommands ?? []
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack {
                Text("Still running").fontWeight(.medium)
                Spacer(minLength: theme.spacing.m)
                if commands.count > 1 {
                    Button("Stop All") { Task { await model.stopAllCommands(in: id) } }.buttonStyle(.wash).controlSize(.small)
                }
            }
            if commands.count > Self.unscrolled {
                ScrollView { rows(commands) }.frame(height: Self.maxHeight)
            } else {
                rows(commands).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.ui(size: theme.type.ui))
        .padding(theme.spacing.m)
        .frame(width: 400)
    }

    private func rows(_ commands: [RunningCommand]) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            ForEach(commands) { RunningCommandRow(command: $0, session: id) }
        }
    }
}

private struct RunningCommandRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let command: RunningCommand
    let session: SessionID
    static let outputLines = 4

    var body: some View {
        // Its output is read once a second, only while the list is open.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: theme.spacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                    Text(command.command).font(.uiMono(size: theme.type.uiSmall)).lineLimit(2).textSelection(.enabled)
                        .help(command.command)
                    Spacer(minLength: theme.spacing.s)
                    Text(Self.elapsed(context.date.timeIntervalSince(command.startedAt)))
                        .font(.ui(.caption)).monospacedDigit().foregroundStyle(.textTertiary)
                    Button(command.isStopping ? "Stopping…" : "Stop") { Task { await model.stopCommand(command.id, in: session) } }
                        .buttonStyle(.wash).controlSize(.small).disabled(command.isStopping)
                        .accessibilityLabel("Stop \(command.command)")
                }
                if command.bySubagent {
                    Text("Started by a subagent").font(.ui(.caption)).foregroundStyle(.textTertiary)
                }
                let output = Self.tail(model.runtimes[session]?.runner.commandOutput(command.id) ?? "")
                if !output.isEmpty {
                    Text(output).font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.textSecondary)
                        .lineLimit(Self.outputLines).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(theme.spacing.s)
        .wash(radius: theme.radius.medium, tint: nil, opacity: 0.05)
        .accessibilityElement(children: .contain)
    }

    /// Whole seconds: it ticks once a second.
    static func elapsed(_ t: TimeInterval) -> String { t < 10 ? "\(max(Int(t), 0))s" : ShellRunView.elapsed(t) }

    /// The last lines that say something, each cut to one line.
    static func tail(_ output: String) -> String {
        output.suffix(2000).split(whereSeparator: \.isNewline).suffix(outputLines).map { $0.prefix(200) }.joined(separator: "\n")
    }
}
