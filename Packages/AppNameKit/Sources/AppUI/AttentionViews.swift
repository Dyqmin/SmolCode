import AppCore
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

/// The Attention state dot (principles.md, "Attention"; ADR 0067): a distinct color *and* shape, never color
/// alone. Needs you: a filled yellow dot, pulsing fast. Working: a gray ring, pulsing slowly. Done, not reviewed:
/// a green half-filled dot, still. Idle: nothing, but the space is kept so titles line up. Reduce Motion
/// stops both pulses.
struct AttentionDot: View {
    let state: AttentionState
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let pulse = AttentionPulse(state), !reduceMotion {
                // One clock for every dot: dots in the same state breathe together, which is calmer.
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    shape.opacity(pulse.opacity(at: context.date))
                }
            } else {
                shape
            }
        }
        .frame(width: size, height: size)
        .help(state.label)
        .accessibilityElement()
        .accessibilityLabel(state.label)
    }

    @ViewBuilder private var shape: some View {
        let color = ThemeColor.attention(state).color
        switch state {
        case .needsYou:
            Circle().fill(color)
        case .working:
            Circle().strokeBorder(color, lineWidth: size * 0.22)
        case .doneUnreviewed:
            ZStack {
                Circle().strokeBorder(color, lineWidth: 1)
                HalfCircle().fill(color)
            }
        case .idle:
            Color.clear
        }
    }
}

/// The pulse of a dot that's waiting on something: a smooth opacity wave (ADR 0067).
struct AttentionPulse: Equatable {
    /// Seconds per full cycle.
    let period: Double
    let minOpacity: Double

    init?(_ state: AttentionState) {
        switch state {
        case .needsYou: period = 1.0; minOpacity = 0.3
        case .working: period = 2.2; minOpacity = 0.35
        case .doneUnreviewed, .idle: return nil
        }
    }

    func opacity(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let wave = (1 + cos(phase * 2 * .pi)) / 2  // 1 → 0 → 1
        return minOpacity + (1 - minOpacity) * wave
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
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,  // raw: half the width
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

/// The Session header: the Session name is the window title; the jump bar and the Session's actions are in
/// the top bar (`TopBarView`, ADR 0041). In place it only shows banners and launch problems, floating over
/// the transcript.
struct SessionHeaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let id = model.selectedSessionID
        let record = model.selectedSession
        VStack(spacing: theme.spacing.s) {
            if let offer = model.leftBehind {
                LeftBehindBanner(offer: offer)
            }
            if id != nil, let note = model.processStatus, note.hasPrefix("Couldn't") {
                HStack(spacing: theme.spacing.m) {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(TintedIconLabelStyle(tint: .red))
                        .font(.callout)
                    DismissButton { model.dismissProcessStatus() }
                }
                .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s).padding(.vertical, theme.spacing.s)
                    .raisedPanel(theme)
                    .padding(.top, theme.spacing.s)
            }
        }
        .frame(maxWidth: .infinity)
        // The window title stays set (Window menu, Mission Control); the top bar shows the jump bar instead.
        .navigationTitle(id == nil ? (model.currentWorkspace?.name ?? AppIdentity.name) : (record?.displayName ?? "New Session"))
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

/// After switching Workspaces: "N Sessions from X are still running idle." Floating glass, with Stop and
/// Keep; never a modal, never automatic (M2 step 30).
struct LeftBehindBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let offer: LeftBehind

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Image(systemName: "moon.zzz").foregroundStyle(.secondary)
            Text(offer.sessions.count == 1
                 ? "1 Session from \(offer.workspaceName) is still running, idle."
                 : "\(offer.sessions.count) Sessions from \(offer.workspaceName) are still running, idle.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Keep") { model.keepLeftBehind() }.buttonStyle(.wash)
            Button("Stop Them") { Task { await model.stopLeftBehind() } }.buttonStyle(.washProminent)
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .raisedPanel(theme)
        .readableColumn(theme)
        .padding(.top, theme.spacing.s)
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        .accessibilityElement(children: .contain)
    }
}
