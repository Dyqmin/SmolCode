import AppKit
import SwiftUI

/// Whether a panel beside the Session shows (ADR 0193). An object per panel, so opening one redraws only what reads
/// that one.
@MainActor @Observable
public final class PanelState {
    public var open: Bool {
        didSet { if open != oldValue { save?(open) } }
    }
    @ObservationIgnored private let save: ((Bool) -> Void)?

    init(open: Bool = false, save: ((Bool) -> Void)? = nil) {
        self.open = open
        self.save = save
    }
}

/// Which child a `toggle` container shows, keyed by the toggle's `id`. Components flip it through the
/// environment (for example "Open in terminal"); the surface stays one view whose content changes.
@MainActor @Observable
public final class ToggleState {
    public var selection: [String: Int] = [:]
    /// Whether a `sidebar` container shows its sidebar (the top bar's toggle flips it).
    public var sidebarVisible = true
    /// `aside` nodes the user hid, by id (the Session bar's button flips the environment card's).
    public var asidesHidden: Set<String> = []

    public func asideVisible(_ id: String) -> Bool { !asidesHidden.contains(id) }
    public func toggleAside(_ id: String) {
        if asidesHidden.contains(id) { asidesHidden.remove(id) } else { asidesHidden.insert(id) }
    }
    /// Panels sliding in or out beside the Session.
    public let slides = PanelSlides()
    /// The sidebar sliding in or out.
    public let sidebarSlides = PanelSlides()
    /// The side pane's tabs (ADR 0194).
    public let sidePane: SidePaneState
    @ObservationIgnored private var panels: [ComponentID: PanelState] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let remembered: Set<ComponentID>

    /// `remembering`: the panels that are open again at the next launch, kept in `defaults` as "<id>Open".
    public init(defaults: UserDefaults? = nil, remembering: Set<ComponentID> = []) {
        self.defaults = defaults
        remembered = remembering
        let pane = Self.makePanel(.sidePane, defaults: defaults, remembered: remembering)
        sidePane = SidePaneState(pane: pane, defaults: remembering.contains(.sidePane) ? defaults : nil)
        panels = [.sidePane: pane]
    }

    /// The panel with this ID (its component's), closed until something opens it.
    public func panel(_ id: ComponentID) -> PanelState {
        if let panel = panels[id] { return panel }
        let panel = Self.makePanel(id, defaults: defaults, remembered: remembered)
        panels[id] = panel
        return panel
    }

    private static func makePanel(_ id: ComponentID, defaults: UserDefaults?, remembered: Set<ComponentID>) -> PanelState {
        guard let defaults, remembered.contains(id) else { return PanelState() }
        let key = "\(id.rawValue)Open"
        return PanelState(open: defaults.bool(forKey: key)) { defaults.set($0, forKey: key) }
    }

    public func selected(_ id: String) -> Int { selection[id] ?? 0 }
    public func select(_ index: Int, in id: String) { selection[id] = index }
}

/// Renders a Layout tree through the Component registry.
public struct LayoutView: View {
    let node: LayoutNode
    let registry: ComponentRegistry
    @Environment(ToggleState.self) private var toggles
    @Environment(MotionSettings.self) private var motion
    @Environment(\.theme) private var theme

    public init(node: LayoutNode, registry: ComponentRegistry) {
        self.node = node
        self.registry = registry
    }

    public var body: some View {
        switch node {
        case .component(let id, let params):
            registry.view(for: id, params: params)
        case .split(let axis, let children):
            if axis == .horizontal {
                HSplitView { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            } else {
                VSplitView { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            }
        case .stack(let axis, let children, let spacing, let padding):
            let gap = theme.spacing.named(spacing)
            Group {
                if axis == .horizontal {
                    PanelRow(spacing: gap) { ForEach(children.indices, id: \.self) { child(children[$0]).environment(\.panelPlace, $0) } }
                } else {
                    VStack(spacing: gap) { ForEach(children.indices, id: \.self) { child(children[$0]) } }
                }
            }
            .padding(theme.spacing.edges(padding))
        case .panel(let content):
            // Panels beside it (Files, side chat) give way before it gets narrower than this.
            let cover = toggles.sidePane.cover, sliding = toggles.slides.distance + toggles.sidebarSlides.distance > 0
            ContentPanel(leading: toggles.sidebarSlides.overhang, trailing: toggles.slides.overhang) { child(content) }.frame(minWidth: ContentPanelMetrics.minWidth)
                .allowsHitTesting(!cover.covering)
                .accessibilityHidden(true, isEnabled: cover.covering)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cover.beside = $0 }
                .panelWidth(ContentPanelMetrics.minWidth...CGFloat.infinity)
                .layoutValue(key: PanelCoveringKey.self, value: cover.settled ? .covered(width: sliding ? cover.beside : nil) : nil)
        case .sidebar(let sidebar, let detail, let rail):
            SidebarContainer(sidebar: child(sidebar), detail: child(detail), rail: rail.map(child))
        case .toggle(let id, let children):
            let index = toggles.selected(id)
            ZStack {
                if children.indices.contains(index) {
                    child(children[index]).transition(.opacity)
                } else {
                    LayoutPlaceholder(message: "Toggle “\(id)” has no child \(index)")
                }
            }
            .animation(theme.spring.animation(reduceMotion: motion.reduceMotion), value: index)
        case .overlay(let base, let top, let bottom, let trailing):
            OverlayContainer(base: child(base), top: top.map(child), bottom: bottom.map(child), trailing: trailing.map(child))
        case .aside(let id, let base, let aside):
            AsideContainer(base: child(base), aside: child(aside), visible: toggles.asideVisible(id))
        case .invalid(let reason):
            LayoutPlaceholder(message: reason)
        }
    }

    private func child(_ node: LayoutNode) -> LayoutView {
        LayoutView(node: node, registry: registry)
    }
}

/// `panel`: the content on a square panel that fills its place, on its own shade. Ink: `palette.content`; system:
/// the text background.
public enum ContentPanelMetrics {
    /// The Session's panel keeps at least this width when panels open beside it (ADR 0112).
    public static let minWidth: CGFloat = 360
    /// The bar across the top of every panel: the hidden title bar's height.
    public static let barHeight: CGFloat = 32
}

public struct ContentPanel<Content: View>: View {
    let leading: CGFloat, trailing: CGFloat
    @ViewBuilder var content: Content
    /// `leading`, `trailing`: how far it draws past its edges, under panels sliding in or out.
    public init(leading: CGFloat = 0, trailing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.leading = leading
        self.trailing = trailing
        self.content = content()
    }
    @Environment(\.theme) private var theme

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor))
                .padding(.leading, -leading).padding(.trailing, -trailing))
            .clipShape(Overhang(leading: leading, trailing: trailing))
    }
}

/// `overlay`: floating children over a base that scrolls under them. The base learns how much is covered
/// through `floatingInsets`; the floating children size to their content.
struct OverlayContainer: View {
    let base: LayoutView
    let top: LayoutView?
    let bottom: LayoutView?
    var trailing: LayoutView? = nil
    @State private var insets = FloatingInsets()
    @Environment(\.asideReserve) private var asideReserve

    var body: some View {
        base
            .environment(\.floatingInsets, { var i = insets; i.trailing = asideReserve; return i }())
            .overlay(alignment: .top) {
                top?.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { insets.top = $0 }
            }
            .overlay(alignment: .bottom) {
                bottom?.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { insets.bottom = $0 }
            }
            .overlay(alignment: .topTrailing) {
                // Beside the readable column, under the top children; it decides itself whether it fits.
                trailing?.environment(\.floatingInsets, insets)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { insets.safeTop = $0 }
            // Only `trailing` reads the width: kept at 0 without one, a resize doesn't change the base's environment
            // on every frame.
            .onGeometryChange(for: CGFloat.self) { trailing == nil ? 0 : $0.size.width } action: { insets.width = $0 }
    }
}

/// `aside` (ADR 0103): a card floating at the top-trailing corner. While it shows and the base keeps at least
/// `minBase` beside it, a readable column stays centered in the whole base and moves left only as far as it must
/// to clear the card: the card's room is `asideReserve` (and `floatingInsets.trailing` through an `overlay`), and each
/// column works out its shift at its own width (`AsideRoom.columnShift`); scroll views keep their full width and their
/// scroller at the edge. In a narrower window the card hides. A card that draws nothing (width 0) takes no room. A
/// hidden card takes no room; its component reads `ToggleState.asideVisible` itself and draws nothing (ADR 0199).
///
/// Nothing here changes while a resize goes on, except when the card hides or shows again: the shift isn't state,
/// so a resize doesn't change the environment on every frame (which also laid the window out twice per frame).
struct AsideContainer: View {
    let base: LayoutView
    let aside: LayoutView
    let visible: Bool
    @Environment(\.theme) private var theme
    @Environment(ToggleState.self) private var toggles
    @Environment(MotionSettings.self) private var motion
    /// The card's width while it shows; kept while the user has it hidden.
    @State private var asideWidth: CGFloat = 0
    /// Whether the base keeps `minBase` beside the card.
    @State private var roomy = true

    static let minBase: CGFloat = 560

    /// Room for the base's scroller at the trailing edge when it always shows. The thin one that shows while scrolling
    /// fits in the card's own margin.
    private var scroller: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    var body: some View {
        let reserve = asideWidth > 0 ? asideWidth + theme.spacing.m * 2 + scroller : 0
        let slides = toggles.slides, sidebar = toggles.sidebarSlides
        let columnLeading: @Sendable (CGFloat) -> CGFloat = { [visible, theme] width in
            let shown = visible && width - reserve >= Self.minBase
            return AsideRoom.column(in: width, reserve: shown ? reserve : 0, theme: theme).x
        }
        base
            .environment(\.asideReserve, visible && roomy ? reserve : 0)
            .modifier(ColumnShift(shift: slides.shift(), distance: slides.distance, laidOut: slides.laidOut(), leading: columnLeading))
            .modifier(ColumnShift(shift: sidebar.shift(), distance: sidebar.distance, laidOut: sidebar.laidOut(), edge: .leading,
                                  leading: columnLeading))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                aside
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if visible { asideWidth = $0 } }
                    .padding(theme.spacing.m)
                    .padding(.trailing, scroller)
                    // Only the opacity: the card's place changes in the same pass, and the slide moves that.
                    .animation(theme.spring.animation(reduceMotion: motion.reduceMotion)) { $0.opacity(roomy ? 1 : 0) }
                    .allowsHitTesting(roomy)
                    .accessibilityHidden(!roomy)
                    // The effect goes on a frame that never changes size: on the card itself it jumped to the new size's
                    // place at once, and the card collapsed (and grew) from the wrong corner.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .modifier(PanelShift(slides, travel: slides.distance))
            }
            .onGeometryChange(for: Bool.self) { $0.size.width - reserve >= Self.minBase } action: { roomy = $0 }
    }
}
