import AppCore
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

/// The Attention state dot (principles.md, "Attention"; ADR 0067): one filled dot for every state, told apart
/// by color and motion. Needs you: yellow, pulsing fast. Working: gray, pulsing slowly. Done, not reviewed:
/// green, still. Idle: nothing, but the space is kept so titles line up. Reduce Motion stops both pulses.
struct AttentionDot: View {
    let state: AttentionState
    var size: CGFloat = 9
    /// On the selected sidebar row, whose fill needs its own shade of the color (ADR 0184).
    var onSelection = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let pulse = AttentionPulse(state), !reduceMotion {
                // Core Animation runs the pulse (no work in the app per frame); one clock for every dot, so dots in
                // the same state breathe together, which is calmer.
                LayerDots(dots: [CGRect(x: 0, y: 0, width: size, height: size)], box: CGSize(width: size, height: size),
                          color: color,
                          animation: LoopingOpacity(period: pulse.period, low: pulse.minOpacity, curve: .wave))
            } else {
                shape
            }
        }
        .frame(width: size, height: size)
        .help(state.label)
        .accessibilityElement()
        .accessibilityLabel(state.label)
    }

    private var color: Color {
        guard onSelection else { return ThemeColor.attention(state).color }
        return switch state {
        case .needsYou: theme.colorOnSelection(\.needsYou)
        case .working: theme.colorOnSelection(\.working)
        case .doneUnreviewed: theme.colorOnSelection(\.done)
        case .idle: .clear
        }
    }

    @ViewBuilder private var shape: some View {
        if state == .idle {
            Color.clear
        } else {
            Circle().fill(color)
        }
    }
}

/// The pulse of a dot that's waiting on something: a smooth opacity wave (ADR 0067), run by Core Animation
/// (`LayerDots`); `opacity(at:)` is the curve it follows.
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
/// cache time left in steps of 1/12, redrawn only when the step or the minute (in the help) changes, never
/// animated. Cold or unknown: no ring.
struct CacheRingDot: View {
    let state: AttentionState
    let warmth: CacheWarmth?
    var onSelection = false
    @Environment(\.theme) private var theme
    /// Even sizes: the dot sits a whole point from the ring on every side, so it stays centered on 1x displays
    /// (15 around 8 left a half point that rounding pushed to one side).
    static let size: CGFloat = 16
    static let dotSize: CGFloat = 8
    static let lineWidth: CGFloat = 1.5

    var body: some View {
        if let warmth, warmth.isWarm(at: Date()) {
            TimelineView(CacheClock.Schedule(warmth: warmth, countdown: false)) { context in
                ring(warmth.remaining(at: context.date))
                    .help(Self.help(state, warmth, now: context.date))
            }
        } else if state != .idle {
            ring(0).help(state.label)
        }
        // Idle and cold draws nothing, so it takes no room: the row's pull requests sit at the edge.
    }

    private func ring(_ remaining: Double) -> some View {
        let line = onSelection ? theme.palette.color(\.onSelection).opacity(Palette.mutedOnSelection) : theme.textColor(.secondary)
        return ZStack {
            if remaining > 0 {
                // Inset by half the line, so the stroke stays inside the frame instead of straddling its edge.
                Circle().inset(by: Self.lineWidth / 2).stroke(line.opacity(0.25), lineWidth: Self.lineWidth)
                Circle().inset(by: Self.lineWidth / 2).trim(from: 0, to: remaining)
                    .stroke(line, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            AttentionDot(state: state, size: Self.dotSize, onSelection: onSelection)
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
            if let offer = model.workspaces.leftBehind {
                LeftBehindBanner(offer: offer)
            }
            if let id, !model.accounts.environmentWarningDismissed, let warning = model.accounts.environmentWarning(model.harness(of: id)) {
                EnvironmentLoginBanner(text: warning)
            }
            if id != nil, let account = model.accounts.notLoggedIn {
                NotLoggedInBanner(account: account)
            }
            ForEach(model.draftCheckout.notices, id: \.self) { notice in
                banner(notice, .orange) { model.draftCheckout.dismiss(notice) }
            }
            if id != nil, let note = model.processStatus, note.hasPrefix("Couldn't") {
                banner(note, .red) { model.dismissProcessStatus() }
            }
        }
        .frame(maxWidth: .infinity)
        // The window title stays set (Window menu, Mission Control); the top bar shows the jump bar instead.
        .navigationTitle(id == nil ? (model.workspaces.current?.name ?? AppIdentity.name) : (model.selectedSessionName ?? "New Session"))
    }

    private func banner(_ text: String, _ tint: Color, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: theme.spacing.m) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(TintedIconLabelStyle(tint: tint))
                .font(.ui(.callout))
            DismissButton(action: dismiss)
        }
        .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s).padding(.vertical, theme.spacing.s)
        .raisedPanel(theme)
        .padding(.top, theme.spacing.s)
    }
}

/// The terminal surface: the Runner-owned SwiftTerm view, or a way to start one (spawned on demand).
struct TerminalPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let id = model.selectedSessionID {
            if let runner = model.terminals[id], runner.isProcessRunning || model.terminals.launching.contains(id) {
                // Inset in the content panel, on the window's shade with a hairline edge (ADR 0096).
                let shape = RoundedRectangle(cornerRadius: theme.radius.large - theme.spacing.xxs, style: .continuous)
                TerminalSurface(runner: runner)
                    .padding(theme.spacing.s)
                    .background(shape.fill(theme.surface == .ink ? theme.palette.color(\.window) : Color(nsColor: .textBackgroundColor)))
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1).allowsHitTesting(false))
                    .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.m)
            } else if model.terminals.launching.contains(id) {
                ProgressView("Starting the terminal…")
            } else {
                ContentUnavailableView {
                    Label("Terminal", systemImage: "terminal")
                } description: {
                    Text("Runs the interactive claude for this Session. Built-ins like /doctor work here.")
                } actions: {
                    Button("Open in Terminal") { Task { await model.terminals.open(id) } }
                }
            }
        }
    }
}

/// After switching Workspaces: "N Sessions from X are still running idle." Floating glass, with Stop and
/// Keep; never a modal, never automatic (M2 step 30).
/// Login variables in the app's environment override every Account (ADR 0109): said from launch, before any
/// Session runs on them.
struct EnvironmentLoginBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(TintedIconLabelStyle(tint: .orange))
                .font(.ui(.callout))
                .fixedSize(horizontal: false, vertical: true)
            DismissButton { model.accounts.dismissEnvironmentWarning() }
        }
        .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s).padding(.vertical, theme.spacing.s)
        .raisedPanel(theme)
        .padding(.top, theme.spacing.s)
        .accessibilityElement(children: .contain)
    }
}

/// A turn found the Session's Account logged out (ADR 0109): names the Account and opens the CLI's login.
struct NotLoggedInBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let account: AccountRecord

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.textSecondary)
            if model.accounts.browserLogin?.account == account {
                Text("Finish logging in to \(account.harness.name) in your browser.").font(.ui(.callout))
                Spacer(minLength: 8)
                Button("Cancel") { model.accounts.cancelBrowserLogin() }.buttonStyle(.wash)
            } else {
                Text("Not logged in to \(account.isDefault ? account.harness.name : "\(account.name) (\(account.harness.name))").").font(.ui(.callout))
                Spacer(minLength: 8)
                Button("Later") { model.accounts.dismissNotLoggedIn() }.buttonStyle(.wash)
                Button("Log In…") { model.accounts.logIn(to: account) }.buttonStyle(.washProminent)
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .raisedPanel(theme)
        .readableColumn(theme)
        .padding(.top, theme.spacing.s)
        .accessibilityElement(children: .contain)
    }
}

struct LeftBehindBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let offer: LeftBehind

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Image(systemName: "moon.zzz").foregroundStyle(.textSecondary)
            Text(offer.sessions.count == 1
                 ? "1 Session from \(offer.workspaceName) is still running, idle."
                 : "\(offer.sessions.count) Sessions from \(offer.workspaceName) are still running, idle.")
                .font(.ui(.callout))
            Spacer(minLength: 8)
            Button("Keep") { model.workspaces.keepLeftBehind() }.buttonStyle(.wash)
            Button("Stop Them") { Task { await model.workspaces.stopLeftBehind() } }.buttonStyle(.washProminent)
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .raisedPanel(theme)
        .readableColumn(theme)
        .padding(.top, theme.spacing.s)
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        .accessibilityElement(children: .contain)
    }
}
