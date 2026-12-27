import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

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
                    Button("Stop All") { model.processes.stopAllCommands(in: id) }.buttonStyle(.wash).controlSize(.small)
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
                    Button(command.isStopping ? "Stopping…" : "Stop") { Task { await model.processes.stopCommand(command.id, in: session) } }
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
