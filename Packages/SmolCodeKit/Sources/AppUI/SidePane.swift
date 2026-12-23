import AppCore
import Layouts
import SwiftUI

/// What the side pane can show as a tab (ADR 0194). To add one: a `ComponentID`, an entry in `all`, and a menu item.
@MainActor struct SidePaneTab: Identifiable {
    let id: ComponentID
    let title: String
    let symbol: String
    /// Shown in the tab's tooltip and the + menu; the menu bar's item has the real one.
    let shortcut: String
    /// Why there's nothing to show now, if so.
    let unavailable: (AppModel) -> String?
    /// Maximized, the composer floats over it (ADR 0200). Not over a tab you type in.
    var floatsComposer = false
    let content: (AppModel) -> AnyView

    static let all: [SidePaneTab] = [
        SidePaneTab(id: .filesPanel, title: "Files", symbol: "folder", shortcut: "⌘⇧E",
                    unavailable: { $0.selectedSessionFolder == nil ? "This Session has no folder." : nil },
                    floatsComposer: true) { model in
            AnyView(Group {
                if let folder = model.selectedSessionFolder { TabPanel { FilesPanel(folder: folder) }.codeThemed() }
            })
        },
        SidePaneTab(id: .changes, title: "Changes", symbol: "plusminus", shortcut: "⇧⌘D",
                    unavailable: { $0.selectedSessionFolder == nil ? "This Session has no folder." : nil },
                    floatsComposer: true) { model in
            AnyView(Group {
                if let folder = model.selectedSessionFolder { TabPanel { ChangesPanel(folder: folder) }.codeThemed() }
            })
        },
        SidePaneTab(id: .sideChat, title: "Side chat", symbol: SideChatSymbol.name, shortcut: "⌘;",
                    unavailable: { _ in nil }) { _ in AnyView(SideChatPanel().modifier(FollowsSidebar())) },
        SidePaneTab(id: .shellTerminal, title: "Terminal", symbol: "terminal", shortcut: "⇧⌘T",
                    unavailable: { $0.canOpenShellTerminal ? nil : "This Session has no folder." }) { _ in
            AnyView(TabPanel { ShellTerminalPanel().modifier(FollowsSidebar()) }.codeThemed())
        },
    ]

    /// A tab as the bar draws it.
    struct BarTab: Identifiable {
        let id: AnyHashable
        let title: String
        let selected: Bool
        let select: () -> Void
        let close: () -> Void
    }

    /// Its tabs in the bar: one, but for side chats (named by their question) and terminals one each.
    func barTabs(_ model: AppModel) -> [BarTab] {
        let pane = model.toggles.sidePane, shown = pane.selected == id
        if id == .shellTerminal, let terminals = model.selectedShellTerminals, !terminals.list.isEmpty {
            return terminals.list.map { terminal in
                BarTab(id: terminal.id, title: terminals.title(of: terminal.id), selected: shown && terminals.active == terminal.id,
                       select: { model.showShellTerminal(terminal.id) }, close: { model.askToCloseShellTerminal(terminal) })
            }
        }
        guard id == .sideChat, let parent = model.selectedSessionID else {
            return [BarTab(id: id, title: title, selected: shown, select: { pane.show(id) }, close: { pane.close(id) })]
        }
        let chats = model.sideChatTabs[parent] ?? SideChatTabs()
        var tabs = chats.tabs.map { chat in
            BarTab(id: chat.id, title: chat.title, selected: shown && chats.active == chat.id,
                   select: { model.showSideChat(chat.id) }, close: { model.closeSideChatTab(chat.id) })
        }
        if chats.showsNew {
            tabs.append(BarTab(id: "new side chat", title: "New side chat", selected: shown && chats.active == nil,
                               select: { model.newSideChat() }, close: { model.closeSideChatTab(nil) }))
        }
        return tabs
    }

    static func with(_ id: ComponentID) -> SidePaneTab? { all.first { $0.id == id } }
}

/// The pane beside the Session (component `sidePane`, ADR 0194): one side panel whose bar holds tabs. One shows at a time;
/// the others that were shown stay as they were (scroll positions, a half-written question) until they or the pane close.
struct SidePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.selectedSessionID != nil {
            SidePanel(.sidePane, title: "Side pane", defaultWidth: 640, range: 300...1400, cover: model.toggles.sidePane.cover) {
                VStack(spacing: 0) {
                    SidePaneBar(pane: model.toggles.sidePane)
                    SidePaneContent(pane: model.toggles.sidePane)
                        .overlay(alignment: .bottom) { FloatingComposer().modifier(FollowsSidebar(part: 0.5)) }  // centered
                }
            }
            .modifier(CloseShellTerminalDialog())
            // Choosing a Session is about the chat, and so is putting something in the composer (code), unless it floats here.
            .onChange(of: model.selectedSessionID) { model.toggles.sidePane.cover.end() }
            .onChange(of: model.composerFocusRequest) {
                if model.composerFloats { model.composerDraft.floatingOpen = true } else { model.toggles.sidePane.cover.end() }
            }
            // The keyboard leaves the composer, which nobody sees now, and comes back with it.
            .onChange(of: model.toggles.sidePane.cover.wanted) { _, wanted in
                if !wanted {
                    if model.toggles.sidePane.isOpen { model.composerFocusRequest += 1 }
                } else if model.sideChatPanelOpen {
                    model.sideChatFocusRequest += 1
                } else if model.shellTerminalShown {
                    model.selectedShellTerminals?.shown?.focus()
                } else {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
            }
        }
    }
}

/// Moves what's in the maximized pane with its leading edge while the sidebar slides (ADR 0201). `part`: how much of the way
/// it goes: half for what's centered. What's at the trailing edge stays, and goes without this.
struct FollowsSidebar: ViewModifier {
    var part: CGFloat = 1
    @Environment(ToggleState.self) private var toggles

    func body(content: Content) -> some View {
        let sidebar = toggles.sidebarSlides
        content.modifier(PanelShift(sidebar, travel: toggles.sidePane.cover.covering ? -sidebar.distance * part : 0))
    }
}

/// The pane's tabs and + for more. More tabs than fit scroll.
private struct SidePaneBar: View {
    let pane: SidePaneState
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme
    @State private var adding = false

    var body: some View {
        let cover = pane.cover, covering = cover.covering
        let sidebar = toggles.sidebarSlides
        // Maximized with the sidebar hidden, the tabs come after the window's controls, as the Session's title does.
        let controls = TitleBar.controlsWidth(theme) + theme.spacing.xs
        let atWindowEdge = covering && !toggles.sidebarVisible && sidebar.overhang == 0
        PanelBar(leading: theme.spacing.s, trailing: theme.spacing.s,
                 overhang: covering ? (sidebar.overhang, toggles.slides.overhang) : (0, 0)) {
            HStack(spacing: theme.spacing.xs) {
                ViewThatFits(in: .horizontal) {
                    tabs
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) { tabs }
                            .onChange(of: selected, initial: true) { _, id in if let id { reader.scrollTo(id) } }
                    }
                }
                .layoutPriority(1)
                Button { adding.toggle() } label: { Label("Open a tab", systemImage: "plus") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .help("Open a tab")
                    .popover(isPresented: $adding, arrowEdge: .bottom) { SidePaneMenu(pane: pane) { adding = false } }
            }
            .padding(.leading, atWindowEdge ? controls : 0)
            .modifier(PanelShift(shift: cover.slide.shift(), distance: cover.slide.distance, travel: atWindowEdge ? -controls : 0))
            .modifier(PanelShift(sidebar, travel: covering ? controls - sidebar.distance : 0))
            Spacer(minLength: 0)
            HStack(spacing: theme.spacing.xs) {
                if covering, chatNeedsYou {
                    Button { cover.end() } label: { StatusPill(state: .needsYou) }
                        .buttonStyle(.plain)
                        .help("Claude is waiting for you in the chat: show it")
                        .accessibilityLabel("Needs you: show the chat")
                }
                Button { cover.toggle() } label: {
                    Label(cover.wanted ? "Show the Chat" : "Maximize Side Pane",
                          systemImage: cover.wanted ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help(cover.wanted ? "Show the chat (⇧⌘M)" : "Maximize over the chat (⇧⌘M)")
                SidePaneToggle.Room()
            }
            // Stays where it is while the pane moves.
            .modifier(PanelShift(shift: cover.slide.shift(), distance: cover.slide.distance, travel: -cover.slide.distance))
        }
    }

    /// The chat under the maximized pane waits for an answer. A side chat's own requests show in its tab.
    private var chatNeedsYou: Bool {
        guard let id = model.selectedSessionID else { return false }
        return model.runtime(for: id)?.pendingRequests.isEmpty == false
    }

    private var selected: AnyHashable? {
        pane.selected.flatMap(SidePaneTab.with)?.barTabs(model).first(where: \.selected)?.id
    }

    private var tabs: some View {
        HStack(spacing: theme.spacing.xs) {
            ForEach(pane.tabs.compactMap(SidePaneTab.with)) { kind in
                ForEach(kind.barTabs(model)) { tab in
                    ClosableTab(name: tab.title, selected: tab.selected, select: tab.select, close: tab.close) {
                        Image(systemName: kind.symbol).font(.ui(size: theme.type.uiSmall))
                        AtMost(width: 160) { Text(tab.title).font(.ui(size: theme.type.ui)).lineLimit(1) }
                    }
                    .foregroundStyle(tab.selected ? .textPrimary : .textSecondary)
                    .help("\(tab.title) (\(kind.shortcut))")
                    .id(tab.id)
                }
            }
        }
    }
}

/// One view at its own width, up to `width` (a `maxWidth` frame would always take all of it).
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The + menu: Files, Changes, a new terminal, a new side chat, then the Session's side chats that have no tab.
private struct SidePaneMenu: View {
    let pane: SidePaneState
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    /// The latest ones; older ones open from their markers in the transcript.
    private static let listed = 8

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            ForEach(SidePaneTab.all.filter { $0.id != .sideChat && $0.id != .shellTerminal }) { tab in
                MenuRow { close(); pane.show(tab.id) } label: {
                    icon(tab.symbol)
                    Text(tab.title)
                    Spacer(minLength: theme.spacing.s)
                    KeyCap(tab.shortcut)
                }
                .disabled(tab.unavailable(model) != nil)
            }
            MenuRow { close(); model.newShellTerminal() } label: {
                icon("terminal")
                Text("New terminal")
            }
            .disabled(model.selectedSessionFolder == nil)
            MenuRow { close(); model.newSideChat() } label: {
                icon(SideChatSymbol.name)
                Text("New side chat")
            }
            .disabled(!model.canStartSideChat)
            let others = model.otherSideChats.prefix(Self.listed)
            if !others.isEmpty {
                Hairline().padding(theme.spacing.xs)
                ForEach(others) { chat in
                    MenuRow { close(); model.showSideChat(chat.id) } label: {
                        icon(SideChatSymbol.name)
                        Text(chat.question).lineLimit(1).foregroundStyle(.textSecondary)
                    }
                    .help(chat.question)
                }
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 240)
        .themedPresentation(theme)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).foregroundStyle(.textSecondary).frame(width: theme.controls.icon)
    }
}

/// Shows or hides the side pane: always at the window's top trailing corner, drawn above the Layout by `AppRootView`, as
/// `WindowControls` are at the leading one. The bar under it keeps its room.
struct SidePaneToggle: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if model.selectedSessionID != nil {
            let open = model.toggles.sidePane.isOpen
            Button { model.toggles.sidePane.togglePane() } label: {
                Label { Text(open ? "Hide Side Pane" : "Show Side Pane") } icon: { PaneIcon(edge: .trailing, open: open) }
            }
            .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
            .help(open ? "Hide the side pane" : "Show the side pane")
            .panelBarControls(theme)
            .padding(.trailing, theme.spacing.s)
        }
    }

    /// The button and the gap before it, inside a bar's trailing `spacing.s`.
    static func room(_ theme: Theme) -> CGFloat { theme.controls.icon + theme.spacing.xxs + theme.spacing.xs }

    /// Its place at the end of a bar.
    struct Room: View {
        @Environment(\.theme) private var theme
        var body: some View { Color.clear.frame(width: SidePaneToggle.room(theme) - theme.spacing.xs, height: 1) }
    }
}

extension EnvironmentValues {
    /// How much of a tab's bottom the floating composer's bar covers: code can scroll clear of it.
    @Entry var floatingComposerRoom: CGFloat = 0
}

private struct SidePaneContent: View {
    let pane: SidePaneState
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        // Once the pane is in place, so nothing is laid out while it moves.
        let room = pane.cover.settled && model.composerFloats ? FloatingComposer.room(theme) : 0
        TabStack {
            ForEach(pane.tabs.filter(pane.built.contains).compactMap(SidePaneTab.with)) { tab in
                let shown = tab.id == pane.selected
                Group {
                    if let why = tab.unavailable(model) {
                        ContentUnavailableView(tab.title, systemImage: tab.symbol, description: Text(why))
                    } else {
                        tab.content(model)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .opacity(shown ? 1 : 0)
                .disabled(!shown)
                .accessibilityHidden(true, isEnabled: !shown)
                .layoutValue(key: TabStack.Tab.self, value: .init(id: tab.id, shown: shown))
            }
        }
        .environment(\.floatingComposerRoom, room)
        .frame(maxHeight: .infinity)
        .clipShape(Overhang(leading: model.toggles.sidePane.uncovers(model.toggles.sidebarSlides), trailing: 0))
    }
}

/// A tab's surface. Maximized, it draws what a sidebar sliding in still uncovers, as the pane's own does.
private struct TabPanel<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(ToggleState.self) private var toggles

    var body: some View {
        ContentPanel(leading: toggles.sidePane.uncovers(toggles.sidebarSlides)) { content }
    }
}

extension SidePaneState {
    /// How far past the pane's leading edge its content shows while the sidebar slides in: only when it's maximized.
    func uncovers(_ sidebar: PanelSlides) -> CGFloat { cover.covering ? sidebar.overhang : 0 }
}

/// The pane's tabs on top of each other. A hidden one keeps the size it was last shown at, so a resize doesn't lay it out,
/// and sits below the pane's edge, where its AppKit views get no clicks, drops or cursors.
private struct TabStack: Layout {
    struct Tab: LayoutValueKey {
        var id: ComponentID
        var shown: Bool
        static let defaultValue: Tab? = nil
    }

    func makeCache(subviews: Subviews) -> [ComponentID: CGSize] { [:] }
    /// Kept when tabs come and go (by default it would be made again).
    func updateCache(_ cache: inout [ComponentID: CGSize], subviews: Subviews) {
        let there = Set(subviews.compactMap { $0[Tab.self]?.id })
        cache = cache.filter { there.contains($0.key) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [ComponentID: CGSize]) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 300))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [ComponentID: CGSize]) {
        for subview in subviews {
            guard let tab = subview[Tab.self] else { continue }
            if tab.shown { cache[tab.id] = bounds.size }
            subview.place(at: CGPoint(x: bounds.minX, y: tab.shown ? bounds.minY : bounds.maxY),
                          proposal: ProposedViewSize(cache[tab.id] ?? bounds.size))
        }
    }

    // None, as `PanelRow`: asked for one, a `Layout` lays its children out to find it.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout [ComponentID: CGSize]) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout [ComponentID: CGSize]) -> CGFloat? { nil }
}

/// A tab in a row of tabs (the side pane's, the open files'): the selected one washed. Hovering shows × over the name's
/// end, the name fading out under it; the tab keeps its width, with no room set aside for ×.
struct ClosableTab<Content: View>: View {
    let name: String
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var hoveringClose = false

    var body: some View {
        HStack(spacing: theme.spacing.xs) { content }
            .padding(.horizontal, theme.spacing.m)
            .frame(height: theme.controls.send)
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    if hovering {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: theme.spacing.m)
                        Color.clear.frame(width: theme.controls.icon - theme.spacing.xxs)
                    }
                }
            }
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? Wash.on : hovering ? Wash.hover : 0)))
            .overlay(alignment: .trailing) {
                if hovering {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                            .frame(width: theme.controls.icon - theme.spacing.xs, height: theme.controls.icon - theme.spacing.xs)
                            .background(Circle().fill(Color.primary.opacity(hoveringClose ? 0.12 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain).foregroundStyle(hoveringClose ? .textPrimary : .textSecondary)
                    .onHover { hoveringClose = $0 }
                    .padding(.trailing, theme.spacing.xs)
                    .help("Close \(name)")
                }
            }
            .contentShape(Capsule(style: .continuous))
            .onTapGesture(perform: select)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
            .accessibilityAction(named: "Close", close)
    }
}
