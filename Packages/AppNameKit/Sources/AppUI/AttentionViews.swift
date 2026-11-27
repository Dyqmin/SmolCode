import AppCore
import Layouts
import Runners
import SessionIndex
import SwiftUI

/// The Attention state dot: a distinct color *and* a distinct static shape, never color alone, never pulsing
/// (principles.md). Filled = needs you, ring = working, half = done but not reviewed, hollow = idle.
struct AttentionDot: View {
    let state: AttentionState
    var size: CGFloat = 9

    var body: some View {
        let color = ThemeColor.attention(state).color
        ZStack {
            switch state {
            case .needsYou:
                Circle().fill(color)
            case .working:
                Circle().strokeBorder(color, lineWidth: size * 0.22)
                Circle().fill(color).frame(width: size * 0.3, height: size * 0.3)
            case .doneUnreviewed:
                Circle().strokeBorder(color, lineWidth: 1)
                HalfCircle().fill(color)
            case .idle:
                Circle().strokeBorder(color, lineWidth: 1)
            }
        }
        .frame(width: size, height: size)
        .help(state.label)
        .accessibilityElement()
        .accessibilityLabel(state.label)
    }
}

/// The left half of a circle.
struct HalfCircle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                 startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Which billing path a Session's turns used, from the JSONL `entrypoint` (ADR 0027).
enum BillingPath {
    static func label(_ entrypointsSeen: String?) -> String? {
        let set = Set((entrypointsSeen ?? "").split(separator: ",").map(String.init))
        let headless = set.contains("sdk-cli"), terminal = set.contains("cli")
        switch (headless, terminal) {
        case (true, true): return "Headless + terminal"
        case (true, false): return "Headless"
        case (false, true): return "Terminal"
        default: return set.first.map { "Other (\($0))" }
        }
    }
}

/// The Session header: name, Attention state text, billing path, and the Strategy switch.
struct SessionHeaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let id = model.selectedSessionID {
            let state = model.attention(of: id)
            let record = model.selectedSession
            HStack(spacing: theme.spacing.s) {
                AttentionDot(state: state)
                VStack(alignment: .leading, spacing: 1) {
                    Text(record?.displayName ?? "New Session").font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(state.label)
                        if let billing = BillingPath.label(record?.entrypointsSeen) {
                            Text("·")
                            Text(billing).help("Which way this Session's turns ran: headless (claude -p) or the terminal")
                        }
                        if let cwd = record?.cwd ?? model.newSessions[id]?.path {
                            Text("·")
                            Text(URL(fileURLWithPath: cwd).lastPathComponent).lineLimit(1)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer()
                if model.launchingTerminal == id { ProgressView().controlSize(.small) }
                if model.showsTerminal {
                    Button("Back to Native") { Task { await model.closeTerminal() } }
                        .keyboardShortcut("t", modifiers: .command)
                        .help("Stop the terminal and continue in the native composer (⌘T)")
                } else {
                    Button("Open in Terminal") { Task { await model.openInTerminal() } }
                        .keyboardShortcut("t", modifiers: .command)
                        .help("Continue this Session in the terminal (⌘T). Switching happens between turns.")
                        .disabled(model.runtime(for: id)?.isTurnActive == true)
                }
                Button("Next Needs You") { model.selectNextNeedsYou() }
                    .keyboardShortcut("j", modifiers: .command)
                    .labelStyle(.iconOnly)
                    .hidden()
                    .frame(width: 0)
            }
            .padding(.horizontal, theme.spacing.m)
            .padding(.vertical, theme.spacing.s)
            if let note = model.processStatus, note.hasPrefix("Couldn't") {
                Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, theme.spacing.m)
            }
        }
    }
}

/// The terminal surface: the Runner-owned SwiftTerm view, or a way to start one (spawned on demand).
struct TerminalPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.selectedSessionID {
            if let runner = model.terminal(for: id), runner.isProcessRunning || model.launchingTerminal == id {
                TerminalSurface(runner: runner)
            } else if model.launchingTerminal == id {
                ProgressView("Starting the terminal…")
            } else {
                ContentUnavailableView {
                    Label("Terminal", systemImage: "terminal")
                } description: {
                    Text(model.hooksUnavailable ?? "Runs the interactive claude for this Session. Built-ins like /doctor work here.")
                } actions: {
                    Button("Open in Terminal") { Task { await model.openInTerminal() } }
                }
            }
        }
    }
}
