import AppCore
import AppKit
import SwiftUI

/// A panel beside the Session: what the shell needs to place it (ADRs 0193, 0202).
public struct SidePanelSpec: Sendable {
    public var defaultWidth: CGFloat
    public var range: ClosedRange<CGFloat>
    /// Below this it's of no use.
    public var minWidth: CGFloat

    public init(defaultWidth: CGFloat, range: ClosedRange<CGFloat>, minWidth: CGFloat = 280) {
        self.defaultWidth = defaultWidth
        self.range = range
        self.minWidth = minWidth
    }
}

/// How the panes' views get what the window shares: SwiftUI's environment ends at a hosting view. The app sets it.
public struct PaneRoot {
    let wrap: @MainActor (AnyView) -> AnyView
    /// Side panels with nothing to show now: gone at once, without a slide.
    let unavailable: Set<ComponentID>

    public init(unavailable: Set<ComponentID> = [], wrap: @escaping @MainActor (AnyView) -> AnyView = { $0 }) {
        self.unavailable = unavailable
        self.wrap = wrap
    }
}

extension EnvironmentValues {
    @Entry public var paneRoot = PaneRoot()
}

/// The panes a Layout names: a sidebar, side panels (components registered with a `SidePanelSpec`), and the rest, the Session's.
struct ShellPlan: Equatable {
    var sidebar: LayoutNode?
    var session: LayoutNode
    var sides: [ComponentID]

    /// Nil for a node that has neither a sidebar nor side panels: SwiftUI lays it out.
    @MainActor init?(_ node: LayoutNode, registry: ComponentRegistry) {
        var detail = node
        if case .sidebar(let sidebar, let content, _) = node {
            self.sidebar = sidebar
            detail = content
        }
        sides = []
        session = detail
        if case .stack(.horizontal, let children, let spacing, let padding) = detail {
            var rest: [LayoutNode] = []
            for child in children {
                if case .component(let id, _) = child, registry.descriptors[id]?.sidePanel != nil { sides.append(id) } else { rest.append(child) }
            }
            if !sides.isEmpty {
                session = rest.count == 1 ? rest[0] : .stack(axis: .horizontal, children: rest, spacing: spacing, padding: padding)
            }
        }
        if sidebar == nil, sides.isEmpty { return nil }
    }
}

/// The window's panes (ADR 0202): an AppKit view that owns where they are, their resize handles, their slides and Maximize, with a
/// SwiftUI hosting view in each.
struct PanelShell: View {
    let plan: ShellPlan
    let registry: ComponentRegistry
    @Environment(ToggleState.self) private var toggles
    @Environment(MotionSettings.self) private var motion
    @Environment(\.theme) private var theme
    @Environment(\.codeTheme) private var codeTheme
    @Environment(\.paneRoot) private var root

    var body: some View {
        let cover = toggles.sidePane.cover
        Host(state: ShellState(sidebarOpen: toggles.sidebarVisible,
                               open: Set(plan.sides.filter { toggles.panel($0).open && !root.unavailable.contains($0) }),
                               covered: cover.wanted, unavailable: root.unavailable),
             plan: plan, registry: registry, root: root, cover: cover, theme: theme, codeTheme: codeTheme,
             spring: motion.reduceMotion ? nil : theme.spring)
            .ignoresSafeArea()
    }

    private struct Host: NSViewRepresentable {
        let state: ShellState
        let plan: ShellPlan
        let registry: ComponentRegistry
        let root: PaneRoot
        let cover: PanelCover
        let theme: Theme
        let codeTheme: Theme?
        let spring: SpringToken?

        func makeNSView(context: Context) -> PanelShellView {
            let view = PanelShellView(cover: cover)
            updateNSView(view, context: context)
            return view
        }

        func updateNSView(_ view: PanelShellView, context: Context) {
            view.build(plan, registry: registry, root: root, theme: theme, codeTheme: codeTheme)
            view.apply(state, spring: spring)
        }

        /// Without it SwiftUI asks AppKit for the view's own size, which solves every pane's constraints: half of a slide's work.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: PanelShellView, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions(by: CGSize(width: 720, height: 440))
        }
    }
}

/// What the shell shows.
struct ShellState: Equatable {
    var sidebarOpen = true
    var open: Set<ComponentID> = []
    /// The side pane is maximized.
    var covered = false
    var unavailable: Set<ComponentID> = []
}

/// A pane's content reaches the window's top and draws its own bar there, so it has no safe area. Without this, AppKit worked one
/// out again for every scroll view in the pane on each step of a resize.
private final class PaneHost: NSHostingView<AnyView> {
    nonisolated override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

/// One pane: a hosting view, and how it moves.
@MainActor private final class Pane {
    let context = PaneContext()
    let host: NSHostingView<AnyView>
    /// Where it's laid out.
    var span: PanelFrames.Span?

    init(_ root: AnyView) {
        host = PaneHost(rootView: root.environmentPane(context))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
    }

    /// The x that a slide keeps in step with, as laid out.
    var reference: CGFloat? { span.map { $0.x + (context.reference?($0.width) ?? 0) } }
}

private extension AnyView {
    func environmentPane(_ context: PaneContext) -> AnyView { AnyView(environment(\.pane, context)) }
}

private extension NSView {
    /// How far a slide has it from where it's laid out, now.
    var slid: CGFloat {
        guard let layer, layer.animation(forKey: PanelShellView.slideKey) != nil, let now = layer.presentation() else { return 0 }
        return now.position.x - layer.position.x
    }
}

final class PanelShellView: NSView {
    fileprivate static let slideKey = "panelSlide"

    private let cover: PanelCover
    private var plan: ShellPlan?
    private var registry: ComponentRegistry?
    private var root = PaneRoot()
    private var theme: Theme?, codeTheme: Theme?
    private(set) var state = ShellState()
    private var spring: SpringToken?

    private let backdrop = NSHostingView(rootView: AnyView(EmptyView()))
    private let corner = PassThroughHost(rootView: AnyView(EmptyView()))
    private var session: Pane?
    private var sidebar: Pane?
    private var sides: [ComponentID: Pane] = [:]
    private var handles: [ComponentID?: PanelHandle] = [:]
    /// Widths asked for; nil is the sidebar.
    private var widths: [ComponentID?: CGFloat] = [:]
    private static let sidebarRange: ClosedRange<CGFloat> = 220...480

    /// A slide's start: where things were on screen when it was asked for.
    private struct Start {
        var panes: [ObjectIdentifier: CGFloat] = [:]
        var anchors: [ObjectIdentifier: CGFloat] = [:]
        var corner: CGFloat = 0
    }
    private var start: Start?
    private var slide = 0
    private(set) var sliding = false
    /// The side pane is laid out over the Session: from the start of growing to the end of shrinking.
    private var covering = false

    init(cover: PanelCover) {
        self.cover = cover
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        for host in [backdrop, corner] {
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.wantsLayer = true
            addSubview(host)
        }
        backdrop.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// `nonisolated`: AppKit asks for every conversion of a point or a rect below this view, many times per frame of a resize, and
    /// Swift checks an isolated override's actor each time.
    nonisolated override var isFlipped: Bool { true }

    // MARK: Contents

    /// Makes the panes for this Layout, and hands them a changed theme.
    func build(_ plan: ShellPlan, registry: ComponentRegistry, root: PaneRoot, theme: Theme, codeTheme: Theme?) {
        self.root = root
        guard plan != self.plan || theme != self.theme || codeTheme != self.codeTheme else { return }
        self.registry = registry
        self.theme = theme
        self.codeTheme = codeTheme
        backdrop.rootView = root.wrap(AnyView(ShellBackdrop()))
        corner.rootView = root.wrap(AnyView(DetailCorner()))
        if plan != self.plan {
            finishSlide()
            for pane in [session, sidebar].compactMap({ $0 }) + sides.values { pane.host.removeFromSuperview() }
            for handle in handles.values { handle.removeFromSuperview() }
            (session, sidebar, sides, handles) = (nil, nil, [:], [:])
            self.plan = plan
        } else {
            session.map { $0.host.rootView = view(plan.session).environmentPane($0.context) }
            if let sidebar, let node = plan.sidebar { sidebar.host.rootView = view(node, sidebar: true).environmentPane(sidebar.context) }
            for (id, pane) in sides { pane.host.rootView = view(.component(id, params: [:])).environmentPane(pane.context) }
        }
        needsLayout = true
    }

    private func view(_ node: LayoutNode, sidebar: Bool = false) -> AnyView {
        guard let registry else { return AnyView(EmptyView()) }
        let content = LayoutView(node: node, registry: registry)
        return root.wrap(sidebar ? AnyView(content.modifier(SidebarSurface())) : AnyView(content))
    }

    /// The panes there should be now: a side panel's while it's open or sliding out, the sidebar's once it has been open.
    private func mount() {
        guard let plan else { return }
        if session == nil { session = add(view(plan.session)) }
        for id in plan.sides where state.open.contains(id) && sides[id] == nil { sides[id] = add(view(.component(id, params: [:]))) }
        if let node = plan.sidebar, sidebar == nil, state.sidebarOpen { sidebar = add(view(node, sidebar: true)) }
        // From back to front.
        let order = [backdrop, session?.host] + plan.sides.map { sides[$0]?.host } + [corner, sidebar?.host]
        for (i, view) in order.compactMap({ $0 }).enumerated() where subviews.firstIndex(of: view) != i {
            addSubview(view, positioned: i == 0 ? .below : .above, relativeTo: i == 0 ? nil : order.compactMap { $0 }[i - 1])
        }
        for id in (plan.sidebar == nil ? [] : [nil]) + plan.sides.map(Optional.some) where handles[id] == nil {
            let handle = PanelHandle(width: theme?.spacing.panelGrab ?? 8) { [weak self] in self?.drag(id, $0) }
            handles[id] = handle
            addSubview(handle)
        }
    }

    private func add(_ root: AnyView) -> Pane {
        let pane = Pane(root)
        addSubview(pane.host)
        return pane
    }

    // MARK: State

    /// Shows `new`: sliding from where things are now, or at once (`spring` nil, the first time, a panel with nothing to show).
    func apply(_ new: ShellState, spring: SpringToken?) {
        self.spring = spring
        var new = new
        if new.covered, !new.open.contains(.sidePane) {
            // Closed: the next time it opens at its own width.
            new.covered = false
            DispatchQueue.main.async { [cover] in cover.end() }
        }
        guard new != state || session == nil else { return }
        let old = state
        let slides = session?.span != nil && spring != nil && new.unavailable == old.unavailable
        if slides, start == nil { start = positions() }
        state = new
        if state.covered { covering = true }
        if !new.sidebarOpen, let sidebar { dropFocus(in: sidebar) }
        mount()
        if !slides {
            finishSlide()
            settle()
        }
        needsLayout = true
    }

    /// What a pane or an anchor is at on screen, mid-slide too.
    private func positions() -> Start {
        var start = Start()
        for pane in panes {
            guard let x = pane.reference else { continue }
            start.panes[ObjectIdentifier(pane)] = x + pane.host.slid
            for anchor in pane.context.anchors {
                start.anchors[ObjectIdentifier(anchor)] = place(of: anchor) + pane.host.slid + anchor.slid
            }
        }
        start.corner = corner.frame.minX + corner.slid
        return start
    }

    private var panes: [Pane] { [session, sidebar].compactMap { $0 } + sides.values }

    /// Where the layout has a view's leading edge, in the shell.
    private func place(of view: NSView) -> CGFloat { convert(view.bounds, from: view).minX }

    // MARK: Layout

    private var frames: PanelFrames {
        PanelFrames(width: bounds.width,
                    sidebar: plan?.sidebar == nil ? nil : .init(open: state.sidebarOpen, width: width(nil)),
                    sides: (plan?.sides ?? []).map { id in
                        .init(open: state.open.contains(id), width: width(id), usable: registry?.descriptors[id]?.sidePanel?.minWidth ?? 0,
                              covers: id == .sidePane && covering)
                    })
    }

    override func layout() {
        super.layout()
        guard let plan, bounds.width > 0, session != nil else { return }
        let start = start
        self.start = nil
        if start != nil { beginSlide() }
        let frames = frames
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Only a slide leaves places uncovered; laid out all the time, it cost every step of a resize.
        if sliding { backdrop.frame = bounds }
        let corner = CGRect(x: frames.session.x, y: ContentPanelMetrics.barHeight, width: Self.cornerSize, height: Self.cornerSize)
        if self.corner.frame != corner { self.corner.frame = corner }
        // What nobody sees waits: a hidden pane is laid out when nothing moves.
        if let session, !session.host.isHidden || !(sliding || inLiveResize) { place(session, frames.session) }
        if let sidebar, let span = frames.sidebar, !sidebar.host.isHidden || !(sliding || inLiveResize) { place(sidebar, span) }
        for (id, span) in zip(plan.sides, frames.sides) {
            guard let pane = sides[id] else { continue }
            // Closing, it keeps the width it has.
            place(pane, state.open.contains(id) ? span : .init(x: bounds.width, width: pane.span?.width ?? span.width))
        }
        placeHandles(frames)
        if let start, let spring {
            for pane in panes where !pane.host.isHidden { pane.host.layoutSubtreeIfNeeded() }
            backdrop.layoutSubtreeIfNeeded()
            move(from: start, on: spring, frames)
        }
    }

    private func place(_ pane: Pane, _ span: PanelFrames.Span) {
        let leading = span.x <= 0 && (pane !== sides[.sidePane] || state.covered), trailing = span.end >= bounds.width - 0.5
        if pane.context.atLeadingEdge != leading { pane.context.atLeadingEdge = leading }
        if pane.context.atTrailingEdge != trailing { pane.context.atTrailingEdge = trailing }
        pane.span = span
        let frame = CGRect(x: span.x, y: 0, width: span.width, height: bounds.height)
        if pane.host.frame != frame { pane.host.frame = frame }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    // MARK: Slides

    private func beginSlide() {
        slide += 1
        for pane in panes where pane.host.isHidden && !(pane === session && state.covered && cover.settled) { pane.host.isHidden = false }
        if !state.covered, cover.settled { cover.settled = false }
        if !sliding { sliding = true; PanelDrag.slides += 1 }
        backdrop.isHidden = false
    }

    /// Everything is laid out as it will be. Each pane moves there from where it was, and in it the anchors, so that on screen each
    /// goes its own way: springs with the same physics add up.
    private func move(from start: Start, on spring: SpringToken, _ frames: PanelFrames) {
        let this = slide
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.slide == this, self.sliding else { return }
                self.finishSlide()
                self.settle()
                self.layoutSubtreeIfNeeded()
            }
        }
        // Shrinking back, the side pane stays wide until it's there.
        let shrinking = covering && !state.covered && state.open.contains(.sidePane)
        for pane in panes {
            guard let x = pane.reference else { continue }
            let from = start.panes[ObjectIdentifier(pane)].map { $0 - x } ?? entrance(of: pane, frames)
            var to: CGFloat = 0
            if shrinking, pane === sides[.sidePane], let i = plan?.sides.firstIndex(of: .sidePane) {
                to = settledFrames.sides[i].x - frames.sides[i].x
            }
            Self.add(pane.host, from: from, to: to, spring)
            for anchor in pane.context.anchors {
                let total = start.anchors[ObjectIdentifier(anchor)].map { $0 - place(of: anchor) } ?? from
                // A pane that shrinks back ends away from where it's laid out: what's leading goes there with it.
                Self.add(anchor, from: total - from, to: anchor.leading ? 0 : -to, spring)
            }
        }
        Self.add(corner, from: start.corner - corner.frame.minX, to: 0, spring)
        CATransaction.commit()
    }

    /// A pane that wasn't there comes in from its edge.
    private func entrance(of pane: Pane, _ frames: PanelFrames) -> CGFloat {
        guard let span = pane.span else { return 0 }
        return pane === sidebar ? -span.end : pane === session ? 0 : bounds.width - span.x
    }

    private var settledFrames: PanelFrames {
        let was = covering
        covering = false
        defer { covering = was }
        return frames
    }

    /// The spring, cut off where it first arrives: its overshoot would show past the edges.
    private static func add(_ view: NSView, from: CGFloat, to: CGFloat, _ spring: SpringToken) {
        view.layer?.removeAnimation(forKey: slideKey)
        guard abs(from) > 0.01 || abs(to) > 0.01, let move = spring.caAnimation(keyPath: "position.x", reduceMotion: false) else { return }
        move.isAdditive = true
        move.fromValue = from
        move.toValue = to
        move.duration = spring.arrival
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        view.layer?.add(move, forKey: slideKey)
    }

    private func finishSlide() {
        start = nil
        for pane in panes {
            pane.host.layer?.removeAnimation(forKey: Self.slideKey)
            for anchor in pane.context.anchors { anchor.layer?.removeAnimation(forKey: Self.slideKey) }
        }
        corner.layer?.removeAnimation(forKey: Self.slideKey)
        guard sliding else { return }
        sliding = false
        backdrop.isHidden = true
        slide += 1
        PanelDrag.slides -= 1
    }

    /// What's out of sight goes: side panels for good, the sidebar and a covered Session hidden, so they aren't drawn, clicked or
    /// reached with Tab.
    private func settle() {
        for (id, pane) in sides where !state.open.contains(id) {
            pane.host.removeFromSuperview()
            sides[id] = nil
        }
        covering = state.covered
        if cover.settled != covering { cover.settled = covering }
        session?.host.isHidden = covering
        sidebar?.host.isHidden = !state.sidebarOpen
        needsLayout = true
    }

    /// The arrow keys would go on moving through a list nobody sees.
    private func dropFocus(in pane: Pane) {
        if let view = window?.firstResponder as? NSView, view.isDescendant(of: pane.host) { window?.makeFirstResponder(nil) }
    }

    // MARK: Widths

    private func range(_ id: ComponentID?) -> ClosedRange<CGFloat> {
        id.map { registry?.descriptors[$0]?.sidePanel?.range ?? 0...0 } ?? Self.sidebarRange
    }

    private static func key(_ id: ComponentID?) -> String { "\(id?.rawValue ?? "sidebar")Width" }

    /// Remembered as "<id>Width".
    private func width(_ id: ComponentID?) -> CGFloat {
        if let width = widths[id] { return width }
        let saved = UserDefaults.standard.object(forKey: Self.key(id)) as? Double
        let width = saved.map { CGFloat($0) } ?? id.map { registry?.descriptors[$0]?.sidePanel?.defaultWidth ?? 0 } ?? 280
        widths[id] = max(0, width)
        return max(0, width)
    }

    private func drag(_ id: ComponentID?, _ drag: PanelHandle.Drag) {
        switch drag {
        case .began:
            PanelDrag.dragging = true
        case .moved(let x):
            let pane = id.map { sides[$0] } ?? sidebar
            guard let span = pane?.span else { return }
            let range = range(id)
            let width = min(max(id == nil ? x - span.x : span.end - x, range.lowerBound), range.upperBound)
            guard width != widths[id] else { return }
            widths[id] = width
            needsLayout = true
        case .ended:
            UserDefaults.standard.set(Double(width(id)), forKey: Self.key(id))
            PanelDrag.dragging = false
        }
    }

    private func placeHandles(_ frames: PanelFrames) {
        guard let plan else { return }
        func place(_ id: ComponentID?, at x: CGFloat, _ shows: Bool) {
            guard let handle = handles[id] else { return }
            if handle.isHidden == shows { handle.isHidden = !shows }
            guard shows else { return }
            let frame = CGRect(x: x - handle.grab / 2, y: 0, width: handle.grab, height: bounds.height)
            if handle.frame != frame { handle.frame = frame }
        }
        if let sidebar = frames.sidebar { place(nil, at: sidebar.end, state.sidebarOpen) }
        for (id, span) in zip(plan.sides, frames.sides) { place(id, at: span.x, state.open.contains(id) && !(id == .sidePane && covering)) }
    }

    private static let cornerSize: CGFloat = 32
}

/// A panel's resize handle: `panelGrab` wide, centered on the line between two panes.
final class PanelHandle: NSView {
    enum Drag { case began, moved(CGFloat), ended }
    let grab: CGFloat
    private let changed: (Drag) -> Void
    /// From the pointer to the edge, where the drag took hold.
    private var offset: CGFloat = 0

    init(width: CGFloat, changed: @escaping (Drag) -> Void) {
        grab = width
        self.changed = changed
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    private func x(_ event: NSEvent) -> CGFloat { superview?.convert(event.locationInWindow, from: nil).x ?? 0 }

    override func mouseDown(with event: NSEvent) {
        offset = frame.midX - x(event)
        changed(.began)
    }
    override func mouseDragged(with event: NSEvent) { changed(.moved(x(event) + offset)) }
    override func mouseUp(with event: NSEvent) { changed(.ended) }
}

private final class PassThroughHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What shows where panes haven't covered their place yet: the bars' shade across the top, the content's under it.
private struct ShellBackdrop: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            PanelBarSurface().frame(height: ContentPanelMetrics.barHeight)
            ContentSurface()
        }
        .accessibilityHidden(true)
    }
}

/// What the bars are drawn on: the sidebar's shade.
public struct PanelBarSurface: View {
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        if theme.surface == .ink { theme.palette.color(\.sidebar) } else { SidebarMaterial() }
    }
}

private struct SidebarSurface: ViewModifier {
    @Environment(\.theme) private var theme
    func body(content: Content) -> some View {
        content.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background { PanelBarSurface() }
    }
}
