import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SystemConfiguration
import SwiftUI

// The sidebar's and the Session's bars, and the environment card (ADR 0103). Each panel has its own bar: the traffic
// lights, Show Sidebar, New Session and Find Session over the sidebar; the Session's "folder / title", the prompt
// cache timer and the panel buttons over the Session. The card shows and hides from the Session's bar (ADR 0199).

/// The `aside` id of the environment card (default-layout.json).
let environmentCardAside = "environmentCard"

/// The window's own controls beside the traffic lights. One set for the window, drawn above the Layout (AppRootView), so
/// toggling the sidebar never swaps the button under the pointer: SwiftUI drops the second click of a quick series on a
/// button that didn't get the first. The bar at the window's leading edge (the sidebar's, or the Session's while the
/// sidebar is hidden) keeps their room with `WindowControlsRoom`.
struct WindowControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Color.clear.frame(width: TitleBar.trafficLightsWidth).allowsHitTesting(false)
            SidebarToggleButton(style: .chromeGhost)
            Button { model.newSessionFromTopBar() } label: { Label("New Session", systemImage: "square.and.pencil") }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help("New Session (⌘N)")
            Button { model.sessionSearch = .workspace } label: { Label("Find Session", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help("Find a Session, here or in any Workspace (⌘K)")
        }
        .panelBarControls(theme)
    }
}

/// The room `WindowControls` takes in a bar.
private struct WindowControlsRoom: View {
    var body: some View { WindowControls().hidden() }
}

/// Component `sidebarBar`.
struct SidebarBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        PanelBar(trailing: theme.spacing.s, inSidebar: true) {
            WindowControlsRoom()
            Spacer(minLength: 0)
        }
    }
}

/// What rounds the Session panel's top leading corner, under its bar: the part of the square outside a rounded corner,
/// drawn over the panel in the bar's color. The panel itself isn't clipped, so its scroll views need no mask.
private struct PanelCorner: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(UnevenRoundedRectangle(topLeadingRadius: radius, style: .continuous).path(in: rect))
        return path
    }
}

/// Component `topBar`: the Session's bar.
struct TopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme

    var body: some View {
        // Whether the bar reaches the traffic lights is read from where the panel is, not from the sidebar's toggle: it
        // gets there when the sidebar's slide ends. Until then the title moves to its place beside them.
        let sidebar = toggles.sidebarSlides, slides = toggles.slides
        let titleAtEdge = TitleBar.controlsWidth(theme) + theme.spacing.xs + theme.spacing.s
        GeometryReader { geo in
            // The side pane's toggle sits over the bar's end while no panel is open beside it. Both ends of a slide count:
            // laid out with the panel in, the bar's controls start (or end) where they are with it out.
            let after = geo.bounds(of: .named(TitleBar.layoutSpace)).map { $0.maxX - geo.size.width } ?? 0
            let toggle = SidePaneToggle.room(theme)
            let atWindowEdge = geo.frame(in: .global).minX < TitleBar.trafficLightsWidth
            PanelBar(trailing: theme.spacing.s, overhang: (sidebar.distance, slides.distance)) {
                if atWindowEdge { WindowControlsRoom() }
                titleBlock.padding(.leading, atWindowEdge ? theme.spacing.s : theme.spacing.ml)
                    .modifier(PanelShift(shift: sidebar.shift(), distance: sidebar.distance,
                                         travel: titleAtEdge - sidebar.distance - theme.spacing.ml))
                Spacer(minLength: theme.spacing.m)
                trailing.padding(.trailing, after < 1 ? toggle : 0)
                    .modifier(PanelShift(shift: slides.shift(), distance: slides.distance,
                                         travel: slides.distance - (after >= 1 && after - slides.distance < 1 ? toggle : 0)))
            }
        }
        .frame(height: TitleBar.height)
        .overlay(alignment: .bottomLeading) {
            // Ink only: the system sidebar's material has no flat color to fill it with.
            if theme.surface == .ink {
                PanelCorner(radius: theme.radius.medium).fill(theme.palette.color(\.sidebar), style: FillStyle(eoFill: true))
                    .frame(width: theme.radius.medium * 2, height: theme.radius.medium * 2)
                    .offset(y: theme.radius.medium * 2)
                    .modifier(PanelShift(shift: sidebar.shift(), distance: sidebar.distance, travel: -sidebar.distance))
                    .allowsHitTesting(false)
            }
        }
        .zIndex(1)  // its popovers open over the content below
        // The changes count: read from the JSONL when a Session opens and after each turn (not while streaming).
        .task(id: ChangesKey(id: model.selectedSessionID, active: model.selectedRuntime?.isTurnActive == true)) {
            if model.selectedSessionID != nil, model.selectedRuntime?.isTurnActive != true { await model.loadChanges() }
        }
    }

    private struct ChangesKey: Equatable {
        var id: SessionID?
        var active: Bool
    }

    @ViewBuilder private var titleBlock: some View {
        let id = model.selectedSessionID
        HStack(spacing: theme.spacing.s + theme.spacing.xxs) {
            HStack(spacing: 0) {
                if let folder = model.selectedFolderName {
                    Text(folder).fontWeight(.medium).foregroundStyle(.textSecondary)
                    Text("/").foregroundStyle(.textQuaternary).padding(.horizontal, theme.spacing.xs + theme.spacing.xxs)
                }
                Text(title).fontWeight(.semibold).foregroundStyle(.primary)
            }
            .font(.ui(size: theme.type.ui))
            .lineLimit(1).truncationMode(.tail)
            .layoutPriority(1)
            if let id, model.drafts[id] == nil { CacheTimerButton().fixedSize() }
        }
    }

    private var title: String {
        guard model.selectedSessionID != nil else { return model.currentWorkspace?.name ?? AppIdentity.name }
        // A fork before its first prompt, named like the desktop app's (ADR 0176).
        if model.selectedSession == nil, let t = model.transcript, t.preview != nil { return "\(t.forkParentTitle) (fork)" }
        return model.selectedSessionName ?? "New Session"
    }

    @ViewBuilder private var trailing: some View {
        HStack(spacing: theme.spacing.s) {
            if let id = model.selectedSessionID {
                EnvironmentButton()
                TerminalButton(id: id)
            }
        }
    }
}

/// Continue the Session in the terminal, or back to native (⌘J).
private struct TerminalButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        if model.launchingTerminal == id {
            ProgressView().controlSize(.small).frame(width: theme.controls.bar, height: theme.controls.bar)
        } else {
            Button {
                Task { model.showsTerminal ? await model.closeTerminal() : await model.openInTerminal() }
            } label: {
                Label(model.showsTerminal ? "Back to Native" : "Terminal", systemImage: "apple.terminal")
            }
            .labelStyle(.iconOnly).buttonStyle(.chrome(on: model.showsTerminal))
            .help(model.showsTerminal ? "Stop the terminal and continue in the native composer (⌘J)"
                  : "Continue this Session in the terminal (⌘J). Switching happens between turns.")
            .disabled(!model.showsTerminal && model.runtime(for: id)?.isTurnActive == true)
        }
    }
}

// MARK: Prompt cache timer and Usage

/// How much of the prompt cache's lifetime is left: a small ring and "4m", "0:40" in amber under a minute, or
/// "–" when cold. Opens Usage (context, cache, Remote Control).
struct CacheTimerButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        let warmth = model.selectedCacheWarmth
        TimelineView(CacheClock.Schedule(warmth: warmth)) { context in
            let left = CacheClock.left(warmth, now: context.date)
            let warn = left > 0 && left < 60
            Button { open.toggle() } label: {
                HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                    CacheRing(fraction: warmth?.remaining(at: context.date) ?? 0, color: CacheClock.color(left, theme), size: 13)  // raw: the bar's small ring
                    Text(CacheClock.short(left, known: warmth != nil)).font(.uiMono(size: theme.type.uiCaption + 0.5))  // raw: 11.5 pt
                }
                .foregroundStyle(warn ? AnyShapeStyle(theme.palette.color(\.needsYou)) : open || hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
                .padding(.horizontal, theme.spacing.s + 1)  // raw: the design's 9 pt
                .frame(height: theme.controls.icon + theme.spacing.xxs)
                .background(Capsule(style: .continuous).fill(
                    warn ? theme.palette.color(\.needsYou).opacity(0.1) : Color.primary.opacity(open ? Wash.on : hovering ? Wash.hover : 0)))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Prompt cache: \(CacheClock.label(left, known: warmth != nil))")
            .accessibilityLabel("Prompt cache \(CacheClock.label(left, known: warmth != nil))")
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            UsagePopover().themedPresentation(theme)
        }
    }
}

enum CacheClock {
    /// Redraws only when something shown changes: a step of the ring (1/12 of the lifetime, principles.md: steps,
    /// not a drain), the minute ("4m"), and with `countdown` each second of the last minute ("0:40"). A cold cache
    /// shows "–" and needs no redraws. For a 5 min cache that is ~75 redraws instead of 300; for 1 h ~130, not 3600.
    ///
    /// Each entry lands 1 ms after its boundary, so the rounding in `remaining(at:)`, `short` and `label` already
    /// sees the new value. Ends on `.distantFuture`: SwiftUI (macOS 26) never delivers the last entry of a finite
    /// schedule and polls for it every frame instead, for good (the cold timer froze at "0:00" and updated the window
    /// ~230 times a second).
    struct Schedule: TimelineSchedule {
        let warmth: CacheWarmth?
        var countdown = true

        func entries(from start: Date, mode: TimelineScheduleMode) -> [Date] {
            guard let warmth else { return [start] }
            let end = warmth.lastResponse.addingTimeInterval(warmth.ttlSeconds)
            guard end > start else { return [start] }
            let step = warmth.ttlSeconds / Double(CacheWarmth.steps)
            var before = Set((0...CacheWarmth.steps).map { Double($0) * step })  // seconds before `end`
            before.formUnion(stride(from: 0, through: warmth.ttlSeconds, by: 60))
            if countdown { before.formUnion((0..<60).map(Double.init)) }
            let dates = before.map { end.addingTimeInterval(0.001 - $0) }.filter { $0 > start }.sorted()
            return [start] + dates + [.distantFuture]
        }
    }

    static func left(_ warmth: CacheWarmth?, now: Date) -> TimeInterval {
        warmth.map { max(0, $0.ttlSeconds - now.timeIntervalSince($0.lastResponse)) } ?? 0
    }

    static func short(_ left: TimeInterval, known: Bool) -> String {
        guard known, left > 0 else { return "–" }
        return left >= 60 ? "\(Int((left / 60).rounded(.up)))m" : String(format: "0:%02d", Int(left))
    }

    static func label(_ left: TimeInterval, known: Bool) -> String {
        guard known else { return "no reply yet" }
        if left <= 0 { return "cold" }
        return left >= 60 ? "warm, \(Int((left / 60).rounded(.up))) min left" : "expires in \(Int(left))s"
    }

    @MainActor static func color(_ left: TimeInterval, _ theme: Theme) -> Color {
        left <= 0 ? Color.primary.opacity(0.2) : left < 60 ? theme.palette.color(\.needsYou) : theme.palette.color(\.done)
    }
}

/// A pie that empties as the cache cools, in a thin ring.
private struct CacheRing: View {
    let fraction: Double
    let color: Color
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: size / 10)
            Circle().trim(from: 0, to: max(0, min(fraction, 1)))
                .stroke(color, style: StrokeStyle(lineWidth: size / 2.2))
                .rotationEffect(.degrees(-90))
                .padding(size / 4)  // raw: the pie sits inside the ring
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Usage (from the cache timer): context, the prompt cache and Remote Control.
struct UsagePopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let usage = model.contextUsage
        let warmth = model.selectedCacheWarmth
        VStack(alignment: .leading, spacing: theme.spacing.ml) {
            Button { Task { await model.showContextReport() } } label: {
                HStack(spacing: theme.spacing.m + theme.spacing.xxs) {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.15), lineWidth: 4)  // raw: ring stroke
                        Circle().trim(from: 0, to: max(0.02, min(usage?.fraction ?? 0, 1)))
                            .stroke(usage.map { UsageLevel($0.fraction) == .neutral ? AnyShapeStyle(.primary) : AnyShapeStyle(UsageLevel($0.fraction).fill) } ?? AnyShapeStyle(.primary),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round))  // raw: ring stroke
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 36, height: 36).padding(theme.spacing.xs)  // raw: the design's 44 pt ring
                    VStack(alignment: .leading, spacing: 1) {
                        Text(usage.map { "Context · \(Int(($0.fraction * 100).rounded()))% used" } ?? "Context").fontWeight(.medium)
                        Text(usage.map { "\(ContextMeterBar.compact($0.tokens)) of \(ContextMeterBar.compact($0.window)) tokens · /compact frees space" }
                             ?? "No reply yet in this Session")
                            .font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(usage == nil)
            .help("Click for the breakdown")
            TimelineView(CacheClock.Schedule(warmth: warmth)) { context in
                let left = CacheClock.left(warmth, now: context.date)
                HStack(spacing: theme.spacing.m + theme.spacing.xxs) {
                    CacheRing(fraction: warmth?.remaining(at: context.date) ?? 0, color: CacheClock.color(left, theme), size: 44)  // raw: the design's ring
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Prompt cache · \(CacheClock.label(left, known: warmth != nil))").fontWeight(.medium)
                        Text("Reply within the timer and the next message is cheaper and faster.")
                            .font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .help("An estimate from the time since the last reply and the cache's lifetime.")
            if let id = model.selectedSessionID, model.canUseRemoteControl(id) {
                Hairline()
                RemoteControlSection(id: id)
            }
        }
        .font(.ui(size: theme.type.ui))
        .padding(theme.spacing.ml + theme.spacing.xxs)
        .frame(width: 340)
    }
}

// MARK: Environment card

/// Where a Session runs (ADR 0103). Only this Mac today; SSH hosts are a later kind.
struct SessionEnvironment: Equatable {
    enum Kind: String { case local = "Local" }
    var name: String
    var kind: Kind

    /// This Mac, by its sharing name ("John's MacBook Pro").
    @MainActor static let local = SessionEnvironment(
        name: (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ProcessInfo.processInfo.hostName, kind: .local)
}

extension AppModel {
    /// The environment a Session runs in. Every Session runs on this Mac for now.
    func environment(for id: SessionID) -> SessionEnvironment { .local }

    /// The selected Session's folder name, for the top bar's "folder / title".
    var selectedFolderName: String? {
        guard let id = selectedSessionID else { return nil }
        let folder = selectedSession?.cwd ?? drafts[id]?.folder?.path ?? newSessions[id]?.path
        return folder.map { URL(fileURLWithPath: $0).lastPathComponent }
    }
}

extension AppModel {
    /// Whether the selected Session's environment card can be shown or hidden. A new Session always has it, in the
    /// center of its screen; the Claude terminal never does.
    var canToggleEnvironment: Bool {
        selectedSessionID.map { drafts[$0] == nil && !showsTerminal } ?? false
    }
}

/// Shows or hides the environment card (⌘I, ADR 0199).
private struct EnvironmentButton: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles

    var body: some View {
        let on = model.canToggleEnvironment && toggles.asideVisible(environmentCardAside)
        Button { toggles.toggleAside(environmentCardAside) } label: {
            Label(on ? "Hide Environment" : "Show Environment", systemImage: "laptopcomputer")
        }
        .labelStyle(.iconOnly).buttonStyle(.chrome(on: on))
        .help(on ? "Hide the environment card (⌘I)" : "Environment, branch, changes and connectors (⌘I)")
        .disabled(!model.canToggleEnvironment)
    }
}

/// Component `environmentCard`: the card at the content's corner while the bar's button is on (ADR 0199). Draws nothing
/// in the terminal, without a Session, or for a new one, whose screen has the card in its center.
struct EnvironmentCard: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = toggles.asideVisible(environmentCardAside)
        ZStack(alignment: .topTrailing) {
            Color.clear.frame(width: 0, height: 0)  // no card measures as no width, so the `aside` keeps no room for it
            if shown, model.canToggleEnvironment, let id = model.selectedSessionID {
                EnvironmentCardContent(id: id)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
            }
        }
        .animation(theme.spring.animation(reduceMotion: reduceMotion), value: shown)
    }
}

/// The card itself: the environment, the branch (before the first prompt, the folder and branch pickers), the Session's
/// changes and its connectors.
struct EnvironmentCardContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        let env = model.environment(for: id)
        let draft = model.drafts[id]
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            row {
                CardIcon(symbol: "laptopcomputer")
                Text(env.name).fontWeight(.medium).lineLimit(1)
                Text(env.kind.rawValue)
                    .font(.ui(size: theme.type.uiCaption - 0.5)).foregroundStyle(.textSecondary)  // raw: the design's 10.5 pt pill
                    .padding(.horizontal, theme.spacing.xs + theme.spacing.xxs).padding(.vertical, 1)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
                Spacer(minLength: 0)
            }
            .padding(.bottom, theme.spacing.xs)
            let branch = model.selectedSession?.gitBranch.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 }
            let totals = draft == nil ? model.changeTotals.flatMap { $0.files > 0 ? $0 : nil } : nil
            if draft != nil || branch != nil || totals != nil || model.mcpFolder(id) != nil {
                Hairline().padding(.horizontal, theme.spacing.xs)
            }
            if let draft {
                FolderChip(id: id)
                if draft.repo != nil { BranchChip(id: id) }
            } else if let branch {
                row {
                    CardIcon(symbol: "arrow.triangle.branch")
                    Text(branch).font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    if let cwd = model.selectedSession?.cwd, model.worktree(at: cwd) != nil {
                        Text("worktree").font(.ui(size: theme.type.uiCaption - 0.5)).foregroundStyle(.textSecondary)  // raw: 10.5 pt pill
                            .padding(.horizontal, theme.spacing.xs + theme.spacing.xxs).padding(.vertical, 1)
                            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
                    }
                    Spacer(minLength: 0)
                }
                .help((model.selectedSession?.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath + " · " } ?? "") + branch)
            }
            if let totals {
                Button {
                    if model.showsChanges { model.toggleChangesPanel() } else { model.showChanges() }
                } label: {
                    CardIcon(symbol: "doc.badge.plus")
                    Text("Changes").foregroundStyle(.primary)
                    Spacer(minLength: theme.spacing.s)
                    HStack(spacing: theme.spacing.xs) {
                        Text("+\(totals.added)").foregroundStyle(theme.palette.color(\.added))
                        Text("−\(totals.removed)").foregroundStyle(theme.palette.color(\.removed))
                    }
                    .font(.uiMono(size: theme.type.uiCaption + 0.5))  // raw: 11.5 pt
                }
                .buttonStyle(CardRowButtonStyle(fill: true, selected: model.showsChanges))
                .help("Changes in this Session: \(totals.files) file\(totals.files == 1 ? "" : "s")")
                .accessibilityLabel("Review changes: \(totals.added) lines added, \(totals.removed) removed")
            }
            if model.mcpFolder(id) != nil {
                ConnectorsChip(id: id)
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 280)
        .font(.ui(size: theme.type.ui))
        .fieldSurface(theme, radius: theme.radius.l)
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: CardRowButtonStyle.gap(theme)) { content() }
            .frame(height: theme.controls.bar + theme.spacing.xxs)
            .padding(.horizontal, CardRowButtonStyle.inset(theme))
    }
}

/// A row icon of the Environment card, in one column: the same width whatever the symbol, so the Mac, branch,
/// Changes and Connectors icons line up.
struct CardIcon: View {
    @Environment(\.theme) private var theme
    let symbol: String
    var body: some View {
        Image(systemName: symbol).foregroundStyle(.textTertiary).frame(width: theme.spacing.ml)
    }
}

/// A clickable row or chip of the Environment card: the same inset, gap and height as the
/// card's plain rows, a wash on hover. `fill` spans the card (Changes); otherwise it hugs its label (the folder,
/// branch and Connectors chips).
struct CardRowButtonStyle: ButtonStyle {
    var fill = false
    var selected = false

    static func inset(_ theme: Theme) -> CGFloat { theme.spacing.s + theme.spacing.xxs }
    static func gap(_ theme: Theme) -> CGFloat { theme.spacing.s + theme.spacing.xxs }

    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration, fill: fill, selected: selected) }

    private struct RowBody: View {
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var enabled
        let configuration: Configuration
        let fill: Bool
        let selected: Bool
        @State private var hovering = false

        var body: some View {
            HStack(spacing: CardRowButtonStyle.gap(theme)) { configuration.label }
                .font(.ui(size: theme.type.ui))
                .foregroundStyle(enabled ? .textSecondary : .textQuaternary)
                .padding(.horizontal, CardRowButtonStyle.inset(theme))
                .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
                .frame(height: theme.controls.bar + theme.spacing.xxs)
                .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? Wash.pressed : selected ? Wash.on : hovering && enabled ? Wash.hover : 0)))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// The Environment card's Connectors chip, like the folder and branch chips: "6 connectors ⌄", opening the
/// folder's switches (ADRs 0134, 0135).
struct ConnectorsChip: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var open = false

    var body: some View {
        let summary = model.connectorSummary(for: id)
        Button { open = true } label: {
            CardIcon(symbol: "powerplug")
            HStack(spacing: theme.spacing.xs) {
                Text(summary).lineLimit(1)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help("Connectors: the tools Claude can use in this folder's Sessions")
        .accessibilityLabel("Connectors: \(summary)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ConnectorsPanel(id: id)
                .padding(.vertical, theme.spacing.s)
                .frame(width: 340)
                .environment(model).themedPresentation(theme)
        }
    }
}
