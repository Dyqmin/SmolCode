import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

// Shared window chrome: title bar metrics, chrome buttons, the status pill, the Workspace card and menu. The top
// bar itself is in TopBar.swift (ADR 0103).

/// Fixed metrics of the hidden title bar the chrome lines up with.
enum TitleBar {
    /// The height the traffic lights are centered in.
    static let height = ContentPanelMetrics.barHeight
    /// Room for the traffic lights (close, minimize, zoom) at the leading edge.
    static let trafficLightsWidth: CGFloat = 72
    /// How far the window's controls reach: the traffic lights and three buttons, with their gaps.
    static func controlsWidth(_ theme: Theme) -> CGFloat {
        trafficLightsWidth + 3 * (theme.spacing.xs + theme.controls.icon + theme.spacing.xxs)
    }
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

extension View {
    /// A `PanelBar`'s height and button size.
    func panelBarControls(_ theme: Theme) -> some View {
        environment(\.chromeCircle, theme.controls.icon + theme.spacing.xxs)  // 24 pt: clear of the window's top edge
            .frame(height: TitleBar.height)
    }
}

/// The bar across the top of a panel (sidebar, Session, Files, side chat). All have the hidden title bar's height
/// and the sidebar's shade, with no lines in or under them, so together they read as one strip across the window;
/// empty space in any of them moves the window.
struct PanelBar<Content: View>: View {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    /// The sidebar's own bar: in the system style it's on the sidebar's material already.
    var inSidebar = false
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xs) { content }
            .padding(.leading, leading).padding(.trailing, trailing)
            .panelBarControls(theme)
            .frame(maxWidth: .infinity)
            .windowDragArea()
            .background {
                if theme.surface == .ink || !inSidebar { PanelBarSurface() }
            }
            .zIndex(1)  // its popovers open over the content below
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
        @Environment(\.chromeCircle) private var circle
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.ui(size: circle == nil ? theme.type.ui : theme.type.uiSmall))
                .foregroundStyle(on ? AnyShapeStyle(theme.palette.onAccentColor)
                                 : hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
                .padding(.horizontal, circle == nil ? theme.spacing.s : 0)
                .frame(minWidth: circle ?? theme.controls.bar, minHeight: circle ?? theme.controls.bar)
                .frame(width: circle, height: circle)  // icon-only chrome in a panel's bar: a true circle
                .background(Capsule(style: .continuous).fill(fill))
                .contentShape(Capsule(style: .continuous))
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hovering = $0 }
        }

        private var fill: AnyShapeStyle {
            if on { return AnyShapeStyle(.tint) }
            if ghost { return AnyShapeStyle(Color.primary.opacity(configuration.isPressed ? Wash.pressed : hovering ? Wash.hover : 0)) }
            return AnyShapeStyle(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.12 : 0.06))
        }
    }
}

extension EnvironmentValues {
    /// Set by `PanelBar` (ADR 0190): chrome buttons below it are icon-only circles of this size.
    @Entry var chromeCircle: CGFloat? = nil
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

    private var tint: KeyPath<Palette, String>? {
        switch state {
        case .needsYou: \.needsYou
        case .doneUnreviewed: \.done
        case .working, .idle: nil
        }
    }

    private var foreground: Color { tint.map { theme.textOnOwnWash($0, opacity: 0.12) } ?? theme.textColor(.secondary) }
    private var background: Color { tint.map { theme.palette.color($0).opacity(0.12) } ?? Color.primary.opacity(0.05) }
}

/// A key cap ("⌃1", "↵", "⇥") in popovers and buttons. `onFill`: inside a filled button (a prominent one's
/// accent), where the caps take the label's color, so they read on any accent, like the desktop app's.
struct KeyCap: View {
    let text: String
    var onFill = false
    @Environment(\.theme) private var theme

    init(_ text: String, onFill: Bool = false) {
        self.text = text
        self.onFill = onFill
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
        Text(text)
            .font(.uiMono(size: theme.type.uiCaption - 0.5, weight: .medium))  // raw: key caps a half step below captions
            .foregroundStyle(onFill ? AnyShapeStyle(.foreground.opacity(0.85)) : AnyShapeStyle(.textSecondary))
            .padding(.horizontal, theme.spacing.xs + 1)
            .padding(.vertical, theme.spacing.xxs)
            .background(shape.fill(onFill ? AnyShapeStyle(.foreground.opacity(0.08)) : AnyShapeStyle(Color.primary.opacity(0.04))))
            .overlay(shape.strokeBorder(onFill ? AnyShapeStyle(.foreground.opacity(0.35)) : AnyShapeStyle(Color.primary.opacity(0.12)),
                                        lineWidth: 1))
            .accessibilityHidden(true)
    }
}

// MARK: Sidebar header and Workspace card

/// The icon of a toggle for a panel at the window's edge: a window with the panel marked off, filled while it's open.
/// Drawn, as SF Symbols has the filled form but no plain one to go with it.
struct PaneIcon: View {
    let edge: HorizontalEdge
    let open: Bool

    var body: some View {
        let window = RoundedRectangle(cornerRadius: 3, style: .continuous)  // raw: the icon's own drawing, as the sizes below
        // One mask, so a translucent color doesn't show where the lines meet.
        Rectangle()
            .mask {
                window.strokeBorder(lineWidth: 1)
                    .background(alignment: edge == .leading ? .leading : .trailing) {
                        ZStack(alignment: edge == .leading ? .trailing : .leading) {
                            Rectangle().opacity(open ? 1 : 0)
                            Rectangle().frame(width: 1)
                        }
                        .frame(width: 6)
                    }
                    .clipShape(window)
            }
            .frame(width: 15, height: 12)
    }
}

/// Shows or hides the sidebar (⌘B).
struct SidebarToggleButton: View {
    @Environment(ToggleState.self) private var toggles
    var style: ChromeButtonStyle = .chrome

    var body: some View {
        Button { toggles.sidebarVisible.toggle() } label: {
            Label { Text(toggles.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") } icon: {
                PaneIcon(edge: .leading, open: toggles.sidebarVisible)
            }
        }
        .labelStyle(.iconOnly).buttonStyle(style)
        .help(toggles.sidebarVisible ? "Hide the sidebar (⌘B)" : "Show the sidebar (⌘B)")
    }
}

/// The current Workspace in one line at the top of the sidebar (ADR 0208): its tile and name, a chevron, and at the
/// end a dot when a Session elsewhere needs you. A click opens the Workspace menu (⇧⌘O).
struct WorkspaceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        @Bindable var model = model
        let ws = model.currentWorkspace
        Button { model.showWorkspaceSwitcher.toggle() } label: {
            HStack(spacing: theme.spacing.s) {
                WorkspaceTile(name: ws?.name ?? "+", index: model.workspaceIndex(ws?.id), size: theme.spacing.l)
                HStack(spacing: theme.spacing.xs) {
                    Text(ws?.name ?? "No Workspace").font(.ui(size: theme.type.ui, weight: .semibold))
                        .foregroundStyle(.primary).lineLimit(1).layoutPriority(1)
                    // The login a Session will use is always in sight (ADR 0109).
                    if ws != nil, !model.workspaceAccount.isDefault {
                        Text(model.workspaceAccount.name).font(.ui(size: theme.type.uiSmall))
                            .foregroundStyle(.textTertiary).lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.ui(size: theme.type.uiCaption - 1, weight: .semibold))  // raw: like a Section's chevron
                        .foregroundStyle(.textSecondary)
                }
                Spacer(minLength: theme.spacing.xs)
                if model.needsYouElsewhere > 0 {
                    AttentionDot(state: .needsYou, size: 7)  // raw: a small dot at the row's end
                        .help("\(model.needsYouElsewhere) need you in other Workspaces")
                }
            }
            // With the sidebar's own margin this puts the tile in line with the Section names and Session titles.
            .padding(.horizontal, theme.spacing.s)
            .frame(height: theme.controls.bar)
            .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                .fill(Color.primary.opacity(model.showWorkspaceSwitcher ? Wash.on : hovering ? Wash.hover : 0)))
            .contentShape(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous))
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
    /// Between a row and a popover.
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

/// The Workspace menu (ADR 0208): each Workspace with its size, and a check mark on the current one or a dot when a
/// Session in it needs you, then the actions. A popover, so it reads like the rest of the chrome.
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
                    Text(ws.name).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: theme.spacing.s)
                    Text(model.summary(of: ws)).font(.ui(size: theme.type.uiSmall)).monospacedDigit()
                        .foregroundStyle(.textTertiary).lineLimit(1)
                    // One place for both marks, so the sizes line up.
                    Group {
                        if ws.id == model.currentWorkspaceID {
                            ChosenMark()
                        } else if let id = ws.id, attention.contains(id) {
                            AttentionDot(state: .needsYou, size: 7).help("A Session here needs you")  // raw: menu dot
                        }
                    }
                    .frame(width: theme.spacing.ml)
                }
                .help(i < 9 ? "Switch with ⌃\(i + 1)" : "")
                .contextMenu {
                    Button("Edit “\(ws.name)”…") { close(); if let id = ws.id { model.workspaceEditor = .edit(id) } }
                }
            }
            if !model.sidebar.workspaces.isEmpty { Hairline().padding(.vertical, theme.spacing.xs).padding(.horizontal, theme.spacing.xs) }
            MenuRow { close(); model.workspaceEditor = .create } label: {
                Text("New Workspace…").foregroundStyle(.textSecondary)
            }
            if !model.sidebar.workspaces.isEmpty {
                MenuRow { close(); model.showWorkspaceManager = true } label: {
                    Text("Manage Workspaces…").foregroundStyle(.textSecondary)
                }
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 360)
    }
}

/// Every Workspace, each opening its editor (name, Account, folders, delete), without switching to it (ADR 0208).
struct WorkspaceManager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var editor: WorkspaceEditor.Mode?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Text("Workspaces").font(.ui(.headline))
            ScrollView {
                VStack(spacing: theme.spacing.xxs) {
                    ForEach(Array(model.sidebar.workspaces.enumerated()), id: \.element.id) { i, ws in
                        MenuRow { if let id = ws.id { editor = .edit(id) } } label: {
                            WorkspaceTile(name: ws.name, index: i, size: theme.controls.icon + theme.spacing.xs + 2)
                            Text(ws.name).lineLimit(1).layoutPriority(1)
                            Spacer(minLength: theme.spacing.s)
                            Text(model.summary(of: ws)).font(.ui(size: theme.type.uiSmall)).monospacedDigit()
                                .foregroundStyle(.textTertiary).lineLimit(1)
                            Image(systemName: "chevron.right").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                                .foregroundStyle(.textTertiary)
                        }
                        .help("Edit “\(ws.name)”")
                    }
                }
            }
            HStack {
                Button("New Workspace…") { editor = .create }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 440, height: 360)
        .sheet(item: $editor) { mode in WorkspaceEditor(mode: mode).environment(model).themedPresentation(theme) }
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
                    .fill(Color.primary.opacity(selected ? Wash.on : hovering ? Wash.hover : 0)))
                .contentShape(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension AppModel {
    /// "3 folders · 12 Sessions" for the Workspace menu, then its Account unless it's the Default Account (ADR 0109).
    func summary(of ws: WorkspaceRecord) -> String {
        let folders = ws.id.flatMap { sidebar.folderCounts[$0] } ?? 0
        let sessions = ws.id.flatMap { sidebar.sessionCounts[$0] } ?? 0
        let account = sidebar.accounts.first { $0.id == ws.accountId }
        let suffix = account.map { $0.isDefault ? "" : " · \($0.name)" } ?? ""
        if folders == 0 && sessions == 0 { return "No folders yet" + suffix }
        return "\(folders) folder\(folders == 1 ? "" : "s") · \(sessions) Session\(sessions == 1 ? "" : "s")" + suffix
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
}
