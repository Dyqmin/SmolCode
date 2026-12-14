import AppKit
import SwiftUI

/// Which child a `toggle` container shows, keyed by the toggle's `id`. Components flip it through the
/// environment (for example "Open in terminal"); the surface stays one view whose content changes.
@MainActor @Observable
public final class ToggleState {
    public var selection: [String: Int] = [:]
    /// Whether a `sidebar` container shows its sidebar (the top bar's toggle flips it).
    public var sidebarVisible = true
    /// The sidebar column's width, so the top bar can line up with it (ADR 0103).
    public var sidebarWidth: CGFloat = 0
    /// `aside` nodes the user hid, by id (the card's own corner button flips the environment card's).
    public var asidesHidden: Set<String> = []

    public func asideVisible(_ id: String) -> Bool { !asidesHidden.contains(id) }
    public func toggleAside(_ id: String) {
        if asidesHidden.contains(id) { asidesHidden.remove(id) } else { asidesHidden.insert(id) }
    }
    public init() {}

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
                    PanelRow(spacing: gap) { ForEach(children.indices, id: \.self) { child(children[$0]) } }
                } else {
                    VStack(spacing: gap) { ForEach(children.indices, id: \.self) { child(children[$0]) } }
                }
            }
            .padding(theme.spacing.edges(padding))
        case .panel(let content):
            // Panels beside it (Files, side chat) give way before it gets narrower than this.
            ContentPanel { child(content) }.frame(minWidth: ContentPanelMetrics.minWidth)
                .panelWidth(ContentPanelMetrics.minWidth...CGFloat.infinity)
        case .sidebar(let sidebar, let detail, let rail):
            NavigationSplitView(columnVisibility: Binding(
                get: { toggles.sidebarVisible ? .all : .detailOnly },
                set: { toggles.sidebarVisible = $0 != .detailOnly })) {
                // The top bar above holds the hidden title bar's strip and the traffic lights (ADR 0103), so the
                // columns start under it.
                child(sidebar).navigationSplitViewColumnWidth(min: 220, ideal: 280)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toggles.sidebarWidth = $0 }
                    .toolbar(removing: .sidebarToggle)  // the top bar has its own
            } detail: {
                HStack(spacing: 0) {
                    // While the sidebar is hidden, the rail holds the traffic lights' place (ADR 0101).
                    if !toggles.sidebarVisible, let rail { child(rail) }
                    child(detail)
                }
                // Beside the sidebar, the other half of the `panelGap`, so the divider sits mid-gap (the sidebar keeps
                // the first half, ADR 0137); without it, `s` from the window's edge.
                .padding(.leading, toggles.sidebarVisible ? theme.spacing.panelHalfGap : theme.spacing.s)
            }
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

/// `panel` (ADR 0090): the content on a rounded panel a step above the window, clipped to its corners. Ink:
/// `palette.content`; system: the text background with a hairline edge.
public enum ContentPanelMetrics {
    /// The Session's panel keeps at least this width when panels open beside it (ADR 0112).
    public static let minWidth: CGFloat = 360
}

public struct ContentPanel<Content: View>: View {
    @ViewBuilder var content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    @Environment(\.theme) private var theme

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.panel, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(theme.surface == .ink ? 0.04 : 0.08), lineWidth: 1).allowsHitTesting(false))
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
    @Environment(\.asideInset) private var asideInset

    var body: some View {
        base
            .environment(\.floatingInsets, { var i = insets; i.trailing = asideInset; return i }())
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
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { insets.width = $0 }
    }
}

/// `aside` (ADR 0103): a card floating at the top-trailing corner. While it shows and the base keeps at least
/// `minBase` beside it, a readable column stays centered in the whole base and moves left only as far as it must
/// to clear the card (`asideInset`, and `floatingInsets.trailing` through an `overlay`); scroll views keep their
/// full width and their scroller at the edge. In a narrower window the card hides. A card that draws nothing
/// (width 0) takes no room. A hidden card is still drawn and takes no room: the component shows its collapsed
/// form, the button that shows it again (ADR 0158), reading `ToggleState.asideVisible` itself.
struct AsideContainer: View {
    let base: LayoutView
    let aside: LayoutView
    let visible: Bool
    @Environment(\.theme) private var theme
    /// The card's width while it shows; its collapsed form's width doesn't count.
    @State private var asideWidth: CGFloat = 0
    @State private var width: CGFloat = 0

    static let minBase: CGFloat = 560

    /// How far a readable column (`readableWidth` plus its `xl` margins) must move left so it stays clear of a card
    /// taking `reserve` at the trailing edge: none while the centered column already clears it, at most `reserve`
    /// (the column then fills what's left). Given as trailing padding, which moves a centered column by half.
    static func columnShift(width: CGFloat, reserve: CGFloat, theme: Theme) -> CGFloat {
        let column = theme.readableWidth + theme.spacing.xl * 2
        return min(reserve, max(0, column + 2 * reserve - width)).rounded()
    }

    /// Room for the base's scroller at the trailing edge: the card sits left of it, never over it.
    private var scroller: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle) }

    var body: some View {
        let reserve = asideWidth > 0 ? asideWidth + theme.spacing.m * 2 + scroller : 0
        let roomy = width - reserve >= Self.minBase
        base
            .environment(\.asideInset, visible && roomy ? Self.columnShift(width: width, reserve: reserve, theme: theme) : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                aside
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if visible { asideWidth = $0 } }
                    .padding(theme.spacing.m)
                    .padding(.trailing, scroller)
                    .opacity(roomy ? 1 : 0)
                    .allowsHitTesting(roomy)
                    .accessibilityHidden(!roomy)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
