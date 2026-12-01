import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

// The window's chrome (ADR 0090): the sidebar's header and Workspace card, and the content panel's header with
// the Session's title, Attention state, details line and actions. Replaces the full-width top bar (ADR 0041).

/// Fixed metrics of the hidden title bar the chrome lines up with.
enum TitleBar {
    /// The height the traffic lights are centered in.
    static let height: CGFloat = 32
    /// Room for the traffic lights (close, minimize, zoom) at the leading edge.
    static let trafficLightsWidth: CGFloat = 72
}

extension View {
    /// Drags the window like a title bar; a double click zooms, as the system title bar does.
    func windowDragArea() -> some View {
        background {
            Color.clear.contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.performZoom(nil) })
        }
    }
}

// MARK: Buttons

/// A round chrome button (header, sidebar header): a symbol in a `controls.bar` circle, or a symbol and a short
/// label in a pill. A neutral wash by default; `on` fills it with the accent (a panel or popover it opened is
/// showing); `ghost` has no fill until hovered.
struct ChromeButtonStyle: ButtonStyle {
    var on = false
    var ghost = false

    func makeBody(configuration: Configuration) -> some View {
        ChromeButtonBody(configuration: configuration, on: on, ghost: ghost)
    }

    private struct ChromeButtonBody: View {
        let configuration: Configuration
        let on: Bool
        let ghost: Bool
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.ui(size: theme.type.ui))
                .foregroundStyle(on ? AnyShapeStyle(theme.palette.onAccentColor)
                                 : hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, theme.spacing.s)
                .frame(minWidth: theme.controls.bar, minHeight: theme.controls.bar)
                .background(Capsule(style: .continuous).fill(fill))
                .contentShape(Capsule(style: .continuous))
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hovering = $0 }
        }

        private var fill: AnyShapeStyle {
            if on { return AnyShapeStyle(.tint) }
            let base = ghost ? 0 : 0.06
            return AnyShapeStyle(Color.primary.opacity(configuration.isPressed ? base + 0.1 : hovering ? base + 0.06 : base))
        }
    }
}

extension ButtonStyle where Self == ChromeButtonStyle {
    static var chrome: ChromeButtonStyle { ChromeButtonStyle() }
    static var chromeGhost: ChromeButtonStyle { ChromeButtonStyle(ghost: true) }
    static func chrome(on: Bool) -> ChromeButtonStyle { ChromeButtonStyle(on: on) }
}

// MARK: Status pill

/// An Attention state as a small capsule: its dot and its name (the header, Session search's preview).
/// Done is green, needs you amber, working and idle neutral.
struct StatusPill: View {
    let state: AttentionState
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
            AttentionDot(state: state, size: 7)  // raw: the pill's dot
            Text(state.label)
        }
        .font(.ui(size: theme.type.uiCaption, weight: .medium))
        .foregroundStyle(foreground)
        .padding(.horizontal, theme.spacing.s + theme.spacing.xxs)
        .padding(.vertical, theme.spacing.xxs + 1)
        .background(Capsule(style: .continuous).fill(background))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.label)
    }

    private var tint: Color? {
        switch state {
        case .needsYou: theme.palette.color(\.needsYou)
        case .doneUnreviewed: theme.palette.color(\.done)
        case .working, .idle: nil
        }
    }

    private var foreground: Color { tint.map { $0.mix(with: .white, by: 0.3) } ?? .secondary }
    private var background: Color { tint?.opacity(0.12) ?? Color.primary.opacity(0.05) }
}

/// A key cap ("⌃1", "↵", "⇥") in popovers and buttons.
struct KeyCap: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.uiMono(size: theme.type.uiCaption - 0.5, weight: .medium))  // raw: key caps a half step below captions
            .foregroundStyle(.secondary)
            .padding(.horizontal, theme.spacing.xs + 1)
            .padding(.vertical, theme.spacing.xxs)
            .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

// MARK: Sidebar header and Workspace card

/// The top of the sidebar: room for the traffic lights, then Hide Sidebar and New Session, in the title bar's
/// height. Drags the window.
struct SidebarHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            Spacer(minLength: TitleBar.trafficLightsWidth)
            SidebarToggleButton(style: .chromeGhost)
            Button { model.newSessionFromTopBar() } label: { Label("New Session", systemImage: "square.and.pencil") }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help("New Session (⌘N)")
        }
        .padding(.trailing, theme.spacing.xs)
        .frame(height: TitleBar.height + theme.spacing.s)
        .windowDragArea()
    }
}

/// While the sidebar is hidden (ADR 0101): a narrow strip on the window's shade, left of the content panel, with
/// the traffic lights at the top and Show Sidebar and New Session stacked under them. The panel then never sits
/// under the traffic lights. Drags the window.
struct SidebarRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.spacing.xs) {
            Color.clear.frame(height: TitleBar.height + theme.spacing.xs)
            SidebarToggleButton(style: .chromeGhost)
            Button { model.newSessionFromTopBar() } label: { Label("New Session", systemImage: "square.and.pencil") }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost).help("New Session (⌘N)")
            Spacer()
        }
        .frame(width: TitleBar.trafficLightsWidth - theme.spacing.m)
        .frame(maxHeight: .infinity)
        .windowDragArea()
    }
}

/// Shows or hides the sidebar (⌘B).
struct SidebarToggleButton: View {
    @Environment(ToggleState.self) private var toggles
    var style: ChromeButtonStyle = .chrome

    var body: some View {
        Button { toggles.sidebarVisible.toggle() } label: {
            Label(toggles.sidebarVisible ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
        }
        .labelStyle(.iconOnly).buttonStyle(style)
        .help(toggles.sidebarVisible ? "Hide the sidebar (⌘B)" : "Show the sidebar (⌘B)")
    }
}

/// The current Workspace as a card at the top of the sidebar: its tile, name and size. A click opens the
/// Workspace menu (⇧⌘O): the Workspaces with ⌃1…⌃9, then adding a folder, a Workspace or a Session.
struct WorkspaceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        @Bindable var model = model
        let ws = model.currentWorkspace
        Button { model.showWorkspaceSwitcher.toggle() } label: {
            HStack(spacing: theme.spacing.m) {
                WorkspaceTile(name: ws?.name ?? "+", index: model.workspaceIndex(ws?.id), size: theme.controls.bar + theme.spacing.xs)
                VStack(alignment: .leading, spacing: 0) {
                    Text(ws?.name ?? "No Workspace").font(.ui(size: theme.type.ui + 1, weight: .semibold))
                        .foregroundStyle(.primary).lineLimit(1)
                    Text(model.workspaceSummary).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: theme.spacing.xs)
                if model.needsYouElsewhere > 0 {
                    AttentionDot(state: .needsYou, size: 7)  // raw: a small dot beside the chevron
                        .help("\(model.needsYouElsewhere) need you in other Workspaces")
                }
                Image(systemName: "chevron.up.chevron.down").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(theme.spacing.s + theme.spacing.xxs)
            .background(RoundedRectangle(cornerRadius: theme.radius.l, style: .continuous)
                .fill(Color.primary.opacity(model.showWorkspaceSwitcher ? 0.08 : hovering ? 0.06 : 0.035)))
            .contentShape(RoundedRectangle(cornerRadius: theme.radius.l, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Switch Workspace (⇧⌘O)")
        .accessibilityLabel("Workspace \(ws?.name ?? "none")")
        .accessibilityHint("Opens the Workspace menu")
        .popover(isPresented: $model.showWorkspaceSwitcher, arrowEdge: .bottom) {
            WorkspaceMenu { model.showWorkspaceSwitcher = false }.themedPresentation(theme)
        }
    }
}

extension Radius {
    /// The Workspace card: between a row and a popover.
    var l: CGFloat { (bubble + large) / 2 + 2 }
}

/// A Workspace's colored square with its initial. Colors cycle by position, so each Workspace keeps one.
struct WorkspaceTile: View {
    let name: String
    let index: Int
    let size: CGFloat
    @Environment(\.theme) private var theme

    /// Warm orange, blue, violet, green, pink, teal.
    static let colors = ["#E8875B", "#7DA2D6", "#A78BFA", "#4ADE80", "#F472B6", "#2DD4BF"]

    var body: some View {
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(.ui(size: size * 0.42, weight: .bold))
            .foregroundStyle(Color(nsColor: NSColor(hex: "#0B0B0D")))
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size / 3, style: .continuous)  // raw: a third of the tile, like an app icon
                .fill(Color(nsColor: NSColor(hex: Self.colors[max(index, 0) % Self.colors.count]))))
            .accessibilityHidden(true)
    }
}

/// The Workspace menu: each Workspace with its ⌃ number and a dot when a Session in it needs you, then the
/// actions. A popover, so it reads like the rest of the chrome.
struct WorkspaceMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let close: () -> Void

    var body: some View {
        let attention = model.workspacesNeedingYou
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            ForEach(Array(model.sidebar.workspaces.enumerated()), id: \.element.id) { i, ws in
                MenuRow(selected: ws.id == model.currentWorkspaceID) {
                    close()
                    if let id = ws.id { model.switchWorkspace(id) }
                } label: {
                    WorkspaceTile(name: ws.name, index: i, size: theme.controls.icon + theme.spacing.xs + 2)
                    Text(ws.name).lineLimit(1)
                    Spacer(minLength: theme.spacing.s)
                    if ws.id != model.currentWorkspaceID, let id = ws.id, attention.contains(id) {
                        AttentionDot(state: .needsYou, size: 7).help("A Session here needs you")  // raw: menu dot
                    }
                    if i < 9 { KeyCap("⌃\(i + 1)") }
                }
                .contextMenu {
                    Button("Edit “\(ws.name)”…") { close(); if let id = ws.id { model.workspaceEditor = .edit(id) } }
                }
            }
            if !model.sidebar.workspaces.isEmpty { Divider().padding(.vertical, theme.spacing.xs).padding(.horizontal, theme.spacing.xs) }
            if let ws = model.currentWorkspace {
                MenuRow { close(); model.addFolderToCurrentWorkspace() } label: {
                    Text("Add Folder to \(ws.name)…").foregroundStyle(.secondary)
                }
                MenuRow { close(); if let id = ws.id { model.workspaceEditor = .edit(id) } } label: {
                    Text("Edit \(ws.name)…").foregroundStyle(.secondary)
                }
            }
            MenuRow { close(); model.workspaceEditor = .create } label: {
                Text("New Workspace…").foregroundStyle(.secondary)
            }
            if model.currentWorkspaceID != nil {
                MenuRow { close(); model.sessionSearch = .unsorted } label: {
                    Text("Import Session…").foregroundStyle(.secondary)
                    Spacer(minLength: theme.spacing.s)
                    if model.sidebar.unsortedCount > 0 {
                        Text("\(model.sidebar.unsortedCount)").font(.ui(.caption)).monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 300)
    }
}

/// One row of a chrome popover: a rounded wash on hover, a stronger one when selected.
struct MenuRow<Label: View>: View {
    var selected = false
    let action: () -> Void
    @ViewBuilder var label: Label
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacing.m) { label }
                .font(.ui(size: theme.type.ui + 0.5))  // raw: popover rows a half step above chrome text
                .frame(maxWidth: .infinity, minHeight: theme.controls.bar + theme.spacing.xs, alignment: .leading)
                .padding(.horizontal, theme.spacing.m)
                .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.06 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension AppModel {
    /// "3 folders · 12 Sessions" for the Workspace card.
    var workspaceSummary: String {
        guard let id = currentWorkspaceID else { return "Group repos into a Workspace" }
        let folders = (try? store.repos(of: id).count) ?? 0
        let sessions = sidebar.sessionCounts[id] ?? 0
        if folders == 0 && sessions == 0 { return "No folders yet" }
        return "\(folders) folder\(folders == 1 ? "" : "s") · \(sessions) Session\(sessions == 1 ? "" : "s")"
    }

    /// The position of a Workspace in the menu (its ⌃ number − 1, and its tile color).
    func workspaceIndex(_ id: Int64?) -> Int {
        sidebar.workspaces.firstIndex { $0.id == id } ?? 0
    }

    /// Workspaces holding a Session that needs you.
    var workspacesNeedingYou: Set<Int64> {
        Set(needsYou.compactMap { try? store.assignment(of: $0)?.workspaceId })
    }

    /// ⌃1…⌃9: the Workspace at that position.
    func switchToWorkspace(at index: Int) {
        guard sidebar.workspaces.indices.contains(index), let id = sidebar.workspaces[index].id else { return }
        switchWorkspace(id)
    }

    /// Adds folders to the current Workspace (a Section each, ADR 0047). Not modal, like the Workspace editor.
    func addFolderToCurrentWorkspace() {
        guard let ws = currentWorkspaceID else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                for url in panel.urls { try? self?.store.addRepo(PathNormalizer.normalize(url.path), to: ws) }
            }
        }
    }
}

// MARK: Header

/// The content panel's header (component `header`, ADR 0090): the Session's title and Attention state over
/// its details line (folder · branch · model · context), which opens Session details; on the trailing edge the
/// changes count, MCP servers, the terminal and Session search. With the sidebar hidden it leads with room for
/// the traffic lights, Show Sidebar, New Session and the Workspace's name.
struct HeaderBar: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme

    static let height: CGFloat = 72

    var body: some View {
        @Bindable var model = model
        HStack(spacing: theme.spacing.s) {
            if !toggles.sidebarVisible, let ws = model.currentWorkspace {
                // The rail beside the panel has Show Sidebar and New Session (ADR 0101).
                Text("\(ws.name) /").font(.ui(size: theme.type.ui)).foregroundStyle(.tertiary).lineLimit(1)
            }
            titleBlock
            Spacer(minLength: theme.spacing.m)
            if let id = model.selectedSessionID { SessionActions(id: id) }
            Button { model.sessionSearch = .workspace } label: { Label("Find Session", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.chrome)
                .help("Find a Session, here or in any Workspace (⌘K)")
        }
        .padding(.leading, theme.spacing.xl + theme.spacing.xs)
        .padding(.trailing, theme.spacing.ml)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .windowDragArea()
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
        @Bindable var model = model
        let id = model.selectedSessionID
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: theme.spacing.m) {
                Text(title).font(.ui(size: theme.type.title + 1, weight: .semibold))  // raw: a step above chrome titles
                    .tracking(-0.2).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                if let id { StatusPill(state: model.attention(of: id)) }
            }
            if id != nil {
                Button { model.showSessionDetails.toggle() } label: { DetailsLine() }
                    .buttonStyle(.plain)
                    .help("Session details")
                    .accessibilityLabel("Session details")
                    .popover(isPresented: $model.showSessionDetails, arrowEdge: .bottom) {
                        SessionDetailsView().themedPresentation(theme)
                    }
            }
        }
        .layoutPriority(1)
    }

    private var title: String {
        guard model.selectedSessionID != nil else { return model.currentWorkspace?.name ?? AppIdentity.name }
        return model.selectedSession?.displayName ?? "New Session"
    }
}

/// "SmolCode · main · Opus 5.5 · 5% ctx (1M)" under the title, monospaced and quiet.
struct DetailsLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let parts = model.detailsLineParts
        HStack(spacing: theme.spacing.s) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                if i > 0 { Text("·").foregroundStyle(.quaternary) }
                Text(part).lineLimit(1).truncationMode(.middle)
            }
            if let id = model.selectedSessionID, model.remoteWanted.contains(id) {
                Text("·").foregroundStyle(.quaternary)
                Text("remote").foregroundStyle(.primary)
            }
            Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
        }
        .font(.uiMono(size: theme.type.uiCaption + 0.5))  // raw: the details line between caption and small
        .foregroundStyle(hovering || model.showSessionDetails ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .padding(.horizontal, theme.spacing.s)
        .padding(.vertical, theme.spacing.xxs)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(hovering || model.showSessionDetails ? 0.06 : 0)))
        .padding(.leading, -theme.spacing.s)
        .contentShape(Capsule(style: .continuous))
        .onHover { hovering = $0 }
    }
}

extension AppModel {
    /// Folder, branch, model and context for the details line.
    var detailsLineParts: [String] {
        var parts = sessionFacts.map(\.text)
        if let usage = contextUsage {
            parts.append("\(Int((usage.fraction * 100).rounded()))% ctx (\(ContextMeterBar.compact(usage.window).uppercased()))")
        }
        return parts
    }
}

/// The trailing actions for the selected Session: the changes count (when it changed files), MCP servers,
/// and the terminal.
private struct SessionActions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        if let totals = model.changeTotals, totals.files > 0 {
            Button {
                if model.showsChanges { model.closeChanges() } else { model.showChanges() }
            } label: {
                HStack(spacing: theme.spacing.xs) {
                    Text("+\(totals.added)").foregroundStyle(model.showsChanges ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.palette.color(\.added)))
                    Text("−\(totals.removed)").foregroundStyle(model.showsChanges ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.palette.color(\.removed)))
                }
                .font(.uiMono(size: theme.type.uiSmall, weight: .medium))
                .padding(.horizontal, theme.spacing.xs)
            }
            .buttonStyle(.chrome(on: model.showsChanges))
            .help("Changes in this Session: \(totals.files) file\(totals.files == 1 ? "" : "s")")
            .accessibilityLabel("Review changes: \(totals.added) lines added, \(totals.removed) removed")
        }
        MCPMenu(id: id)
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

// MARK: Session details

/// Session details (ADR 0091): where the Session runs, usage as tiles, the prompt cache and Remote Control. A
/// popover from the header's details line; it replaces the Session cards (ADR 0057).
struct SessionDetailsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let id = model.selectedSessionID
        VStack(alignment: .leading, spacing: theme.spacing.ml) {
            Grid(alignment: .leading, horizontalSpacing: theme.spacing.m, verticalSpacing: theme.spacing.s) {
                ForEach(model.sessionDetailRows, id: \.label) { row in
                    GridRow {
                        Text(row.label).foregroundStyle(.secondary)
                        Text(row.value).font(row.mono ? .uiMono(size: theme.type.uiSmall) : .ui(size: theme.type.ui))
                            .lineLimit(1).truncationMode(.middle).help(row.help)
                    }
                }
            }
            .font(.ui(size: theme.type.ui))
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: theme.spacing.ml) {
                    HStack(spacing: theme.spacing.s) {
                        ContextTile()
                        LimitTile(title: "This week", window: model.planLimits?.weekly, now: context.date)
                        LimitTile(title: "5-hour", window: model.planLimits?.fiveHour, now: context.date)
                    }
                    CacheLine(warmth: model.selectedCacheWarmth, now: context.date)
                }
            }
            if let id, model.canUseRemoteControl(id) {
                Divider()
                RemoteControlSection(id: id)
            }
        }
        .padding(theme.spacing.l)
        .frame(width: 380)
    }
}

/// One usage tile: a small label over a large value.
private struct UsageTile: View {
    let label: String
    let value: String
    var level: UsageLevel? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.spacing.xs) {
            Text(label).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.ui(size: theme.type.title3, weight: .semibold)).monospacedDigit()
                .foregroundStyle(level.map { $0 == .neutral ? AnyShapeStyle(.primary) : AnyShapeStyle($0.fill) } ?? AnyShapeStyle(.primary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, theme.spacing.m + theme.spacing.xxs)
        .background(RoundedRectangle(cornerRadius: theme.radius.large - theme.spacing.xs, style: .continuous)
            .fill(theme.surface == .ink ? theme.palette.color(\.panel) : Color.primary.opacity(0.05)))
    }
}

extension Typography {
    /// A tile's value: between chrome text and a title.
    var title3: CGFloat { title - 2 }
}

/// Context: the share used, labelled with the window; a click opens the breakdown (ADR 0058).
private struct ContextTile: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let usage = model.contextUsage
        Button { Task { await model.showContextReport() } } label: {
            UsageTile(label: "Context · \(usage.map { ContextMeterBar.compact($0.window).uppercased() } ?? "—")",
                      value: usage.map { $0.fraction.formatted(.percent.precision(.fractionLength(0))) } ?? "—",
                      level: usage.map { UsageLevel($0.fraction) })
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(usage == nil)
        .help(usage.map { ContextMeterBar.help($0) + ". Click for the breakdown." } ?? "No reply yet in this Session.")
    }
}

/// A plan limit; a click refreshes both (ADR 0052).
private struct LimitTile: View {
    @Environment(AppModel.self) private var model
    let title: String
    let window: PlanLimits.Window?
    let now: Date

    var body: some View {
        let fresh = window.flatMap { w in (w.resetsAt.map { $0 > now } ?? true) ? w : nil }
        Button { Task { await model.refreshPlanLimits() } } label: {
            UsageTile(label: title,
                      value: model.refreshingPlanLimits ? "…" : fresh.map { $0.utilization.formatted(.percent.precision(.fractionLength(0))) } ?? "—",
                      level: fresh.map { UsageLevel($0.utilization) })
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.refreshingPlanLimits)
        .help(fresh?.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened)). Click to refresh (no API call)." }
              ?? "Click to read the plan limits (no API call).")
    }
}

/// "Prompt cache        ● Warm · 4 min left".
private struct CacheLine: View {
    let warmth: CacheWarmth?
    let now: Date
    @Environment(\.theme) private var theme

    var body: some View {
        let left = warmth.map { max(0, $0.ttlSeconds - now.timeIntervalSince($0.lastResponse)) } ?? 0
        let state: AttentionState = left > 60 ? .doneUnreviewed : left > 0 ? .needsYou : .idle
        let text = warmth == nil ? "No reply yet" : left <= 0 ? "Cold" : left >= 60 ? "Warm · \(Int((left / 60).rounded(.up))) min left" : "Expires in \(Int(left))s"
        HStack {
            Text("Prompt cache")
            Spacer()
            HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                if state != .idle { Circle().fill(state == .needsYou ? theme.palette.color(\.needsYou) : theme.palette.color(\.done)).frame(width: 7, height: 7) }  // raw: pill dot
                Text(text)
            }
            .font(.ui(size: theme.type.uiCaption, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, theme.spacing.s + theme.spacing.xxs).padding(.vertical, theme.spacing.xxs + 1)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.05)))
        }
        .font(.ui(size: theme.type.ui))
        .help("An estimate from the time since the last reply and the cache's lifetime.")
    }
}

struct SessionDetailRow {
    var label: String
    var value: String
    var mono: Bool
    var help: String
}

extension AppModel {
    /// Folder (full path), branch and model, for Session details.
    var sessionDetailRows: [SessionDetailRow] {
        guard let id = selectedSessionID else { return [] }
        var rows: [SessionDetailRow] = []
        let record = selectedSession
        if let folder = record?.cwd ?? drafts[id]?.folder?.path ?? newSessions[id]?.path {
            let short = (folder as NSString).abbreviatingWithTildeInPath
            let worktree = worktree(at: folder)
            rows.append(SessionDetailRow(label: worktree == nil ? "Folder" : "Worktree", value: short, mono: true, help: short))
        }
        if let branch = record?.gitBranch, !branch.isEmpty, branch != "HEAD" {
            rows.append(SessionDetailRow(label: "Branch", value: branch, mono: true, help: "Git branch at the last reply"))
        }
        if let raw = sessionModel(id) ?? record?.model, !raw.isEmpty, raw != "<synthetic>" {
            rows.append(SessionDetailRow(label: "Model", value: ModelName.display(raw), mono: false, help: raw))
        }
        return rows
    }
}
