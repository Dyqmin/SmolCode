import AppCore
import Layouts
import ReadModel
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

/// The Attention dot with the Cache ring around it (glossary, "Cache ring"): a thin arc for the estimated
/// cache time left, redrawn every 5 s in steps of 1/12, never animated. Cold or unknown: no ring.
struct CacheRingDot: View {
    let state: AttentionState
    let warmth: CacheWarmth?
    static let size: CGFloat = 15

    var body: some View {
        if let warmth, warmth.isWarm(at: Date()) {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                ring(warmth.remaining(at: context.date))
                    .help(Self.help(state, warmth, now: context.date))
            }
        } else {
            ring(0).help(state.label)
        }
    }

    private func ring(_ remaining: Double) -> some View {
        ZStack {
            if remaining > 0 {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 1.5)
                Circle().trim(from: 0, to: remaining)
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            AttentionDot(state: state, size: 8)
        }
        .frame(width: Self.size, height: Self.size)
        .transaction { $0.animation = nil }  // steps, not a drain
        .accessibilityElement()
        .accessibilityLabel(state.label)
        .accessibilityValue(remaining > 0 ? "cache warm" : "")
    }

    static func help(_ state: AttentionState, _ w: CacheWarmth, now: Date) -> String {
        let left = max(0, w.ttlSeconds - now.timeIntervalSince(w.lastResponse))
        let minutes = Int((left / 60).rounded(.up))
        var s = "\(state.label). Cache warm, about \(minutes) min left of \(w.ttl == .oneHour ? "1 h" : "5 min") (an estimate)"
        if let hit = w.hitRatio { s += ". \(Int((hit * 100).rounded()))% of the last call came from cache" }
        return s + "."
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
    /// For the toolbar subtitle: "ran headless", "ran in the terminal", "ran headless and in the terminal".
    static func phrase(_ entrypointsSeen: String?) -> String? {
        switch label(entrypointsSeen) {
        case "Headless"?: "ran headless"
        case "Terminal"?: "ran in the terminal"
        case "Headless + terminal"?: "ran headless and in the terminal"
        case let other?: other.lowercased()
        case nil: nil
        }
    }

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

/// The Session header, drawn in the window's toolbar (visual-design.md): the Session name is the window
/// title, its Attention state, repo, branch and billing path the subtitle, and the transcript/terminal
/// switch is a toolbar button. In place it only shows launch problems, floating over the transcript.
struct SessionHeaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let id = model.selectedSessionID
        let record = model.selectedSession
        VStack(spacing: 0) {
            if id != nil, let note = model.processStatus, note.hasPrefix("Couldn't") {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(TintedIconLabelStyle(tint: .red))
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(.regular, in: .rect(cornerRadius: theme.radius.large, style: .continuous))
                    .padding(.top, theme.spacing.s)
            }
        }
        .frame(maxWidth: .infinity)
        .navigationTitle(id == nil ? (model.currentWorkspace?.name ?? AppIdentity.name) : (record?.displayName ?? "New Session"))
        .navigationSubtitle(id.map { subtitle($0, record) } ?? "")
        .toolbar {
            if let id {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if model.showsChanges { model.closeChanges() } else { model.showChanges() }
                    } label: {
                        Label(model.showsChanges ? "Back to Transcript" : "Changes", systemImage: "plus.forwardslash.minus")
                    }
                    .help(model.showsChanges ? "Back to the transcript (Esc)" : "Files this Session changed")
                }
                ToolbarItem(placement: .primaryAction) {
                    if model.launchingTerminal == id {
                        ProgressView().controlSize(.small)
                    } else if model.showsTerminal {
                        Button { Task { await model.closeTerminal() } } label: {
                            Label("Back to Native", systemImage: "text.bubble")
                        }
                        .help("Stop the terminal and continue in the native composer (⌘T)")
                    } else {
                        Button { Task { await model.openInTerminal() } } label: {
                            Label("Open in Terminal", systemImage: "apple.terminal")
                        }
                        .help("Continue this Session in the terminal (⌘T). Switching happens between turns.")
                        .disabled(model.runtime(for: id)?.isTurnActive == true)
                    }
                }
            }
        }
    }

    private func subtitle(_ id: SessionID, _ record: SessionRecord?) -> String {
        var parts = [model.attention(of: id).label]
        if let cwd = record?.cwd ?? model.newSessions[id]?.path { parts.append(URL(fileURLWithPath: cwd).lastPathComponent) }
        if let branch = record?.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        if let billing = BillingPath.phrase(record?.entrypointsSeen) { parts.append(billing) }
        return parts.joined(separator: " · ")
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
