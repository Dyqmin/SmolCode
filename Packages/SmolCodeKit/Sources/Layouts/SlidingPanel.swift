import AppKit
import SwiftUI

/// A panel resize handle being dragged. To AppKit that isn't a live resize (`inLiveResize` stays false), so views
/// that measure by width (the transcript) check `isActive` too and finish their work on `didEnd`, as they do on
/// `NSWindow.didEndLiveResizeNotification` (ADR 0157).
@MainActor public enum PanelDrag {
    public static var isActive: Bool { dragging || slides > 0 }
    public static let didEnd = Notification.Name("PanelDragDidEnd")
    static fileprivate(set) var dragging = false { didSet { ended(from: oldValue || slides > 0) } }
    /// Panels sliding in or out now (`SlidingPanel`): a changing width, like a drag.
    static fileprivate(set) var slides = 0 { didSet { ended(from: dragging || oldValue > 0) } }

    private static func ended(from wasActive: Bool) {
        if wasActive, !isActive { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// A panel beside the Session (sidebar, Files, side chat) that slides in from its edge of the window and out again on
/// the spring (ADRs 0191, 0192, 0201), at its final width throughout. It's open from the start when it first appears that way (launch, another
/// Session): no slide.
public struct SlidingPanel<Content: View>: View {
    /// The window's edge it slides from.
    let edge: HorizontalEdge
    let open: Bool
    let width: ClosedRange<CGFloat>
    /// The width it needs to be of use (`PanelRow`).
    let usable: CGFloat
    /// Set for a panel that can be maximized.
    let cover: PanelCover?
    /// Closed, it stays laid out past the window's edge, so opening it again doesn't build it first.
    let keeps: Bool
    @ViewBuilder let content: Content
    /// Its place among the panels at that edge, leading first: where the Layout has it.
    @Environment(\.panelPlace) private var place
    @Environment(\.theme) private var theme
    @Environment(MotionSettings.self) private var motion
    @Environment(ToggleState.self) private var toggles
    /// Still drawn while it slides out.
    @State private var shown: Bool
    /// It has been open.
    @State private var built: Bool
    /// Counts slides, so the end of one that was turned around does nothing.
    @State private var slide = 0
    @State private var sliding = false
    /// The same for growing over the Session and back.
    @State private var coverSlide = 0
    @State private var coverSliding = false
    /// The width the row gives it, which may be less than it asks for. Not observed: only the next slide reads it.
    @State private var given = Given()

    private final class Given {
        /// Its whole width, also what it covers while maximized.
        var full: CGFloat?
        /// Its controls while it's kept closed, which take no keyboard focus until it opens.
        var unfocusable: [NSControl] = []

        func takeFocusAgain() {
            for control in unfocusable { control.refusesFirstResponder = false }
            unfocusable = []
        }
    }

    public init(edge: HorizontalEdge = .trailing, open: Bool, width: ClosedRange<CGFloat>, usable: CGFloat = 0,
                cover: PanelCover? = nil, keeps: Bool = false, @ViewBuilder content: () -> Content) {
        self.edge = edge
        self.open = open
        self.width = width
        self.usable = usable
        self.cover = cover
        self.keeps = keeps
        self.content = content()
        _shown = State(initialValue: open)
        _built = State(initialValue: open)
    }

    private var slides: PanelSlides { edge == .trailing ? toggles.slides : toggles.sidebarSlides }

    /// How much wider than its place it is while maximized. Read when needed: nothing follows it.
    private var extra: CGFloat { cover?.covering == true ? cover?.beside ?? 0 : 0 }

    /// How far it moves over a slide. Maximized, it goes all its width out by itself, and stays while others slide.
    private var travel: CGFloat {
        guard edge == .trailing else { return -slides.distance }
        guard covering else { return slides.distance }
        return sliding ? given.full ?? slides.distance + extra : 0
    }

    private var covering: Bool { cover?.covering == true }
    /// The width the row gave it, without what it covers.
    private var givenWidth: CGFloat { given.full.map { $0 - extra } ?? width.upperBound }
    /// Sliding out, or kept: the row is laid out without it.
    private var leaving: PanelLeaving? {
        !open && (sliding || keeps) ? PanelLeaving(width: givenWidth, edge: edge) : nil
    }

    public var body: some View {
        if open || shown || (keeps && built) {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                    guard leaving == nil else { return }
                    given.full = $0
                    slides.measured(place, width: $0 - extra)
                }
                // Maximized, it's laid out over the Session both ways.
                .modifier(SlidesWithPanels(slides, from: place, laidOutIn: covering, travel: travel))
                .modifier(SlidesWithPanels(cover?.slide, laidOutIn: true, travel: cover?.slide.distance ?? 0))
                // Not `allowsHitTesting(open)`: with it off, every row of a list in the panel was updated on every frame.
                .accessibilityHidden(true, isEnabled: !open && !sliding)
                .onChange(of: open, initial: true) { if open != shown || sliding { move() } }
                .onChange(of: cover?.wanted == true) { moveCover() }
                .onDisappear {
                    finish()
                    finishCover()
                    cover?.reset()
                }
                .panelWidth(width, usable: usable)
                .layoutValue(key: PanelCoveringKey.self, value: covering ? .covers : nil)
                .layoutValue(key: PanelLeaving.self, value: leaving)
        }
    }

    private func move() {
        slide += 1
        let this = slide, open = open, slides = slides
        if open { given.takeFocusAgain() }
        shown = true
        if !built { built = true }
        guard let spring = theme.spring.animation(reduceMotion: motion.reduceMotion) else {
            finish()
            shown = open
            return
        }
        // Closing, it travels the width it has: in a narrow window that's not the one it asks for.
        slides.begin(place, width: open ? width.upperBound : givenWidth, open: open)
        // The Session is there as a maximized panel slides off it.
        if cover?.settled == true { cover?.settled = false }
        if !sliding { sliding = true; PanelDrag.slides += 1 }
        DispatchQueue.main.async {
            guard this == slide else { return }
            finishLayout()
            withAnimation(spring) { slides.move(place, to: open ? 1 : 0) }
            // Done where the spring first arrives: the effects stop at the edge, so its overshoot shows nothing.
            DispatchQueue.main.asyncAfter(deadline: .now() + theme.spring.arrival) {
                guard this == slide else { return }
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) {
                    shown = open
                    finish()
                }
            }
        }
    }

    /// Grows over the Session, or shrinks back: laid out wide throughout, only moved.
    private func moveCover() {
        guard let cover, open else { return }
        coverSlide += 1
        let this = coverSlide, wanted = cover.wanted
        cover.settled = false
        let end = {
            cover.covering = wanted
            cover.settled = wanted
            finishCover()
        }
        guard let spring = theme.spring.animation(reduceMotion: motion.reduceMotion) else { return end() }
        cover.covering = true
        cover.slide.begin(0, width: cover.beside, open: wanted)
        if !coverSliding { coverSliding = true; PanelDrag.slides += 1 }
        DispatchQueue.main.async {
            guard this == coverSlide else { return }
            finishLayout()
            withAnimation(spring) { cover.slide.move(0, to: wanted ? 1 : 0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + theme.spring.arrival) {
                guard this == coverSlide else { return }
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still, end)
            }
        }
    }

    /// A kept panel is out of sight with its views still in the window: the arrow keys would go on moving through its list, and
    /// Tab would go back into it. `disabled` doesn't keep a `List` from taking the focus.
    private static func dropFocusPastEdge(_ given: Given) {
        given.takeFocusAgain()
        for window in NSApp.windows {
            guard let content = window.contentView else { continue }
            func past(_ view: NSView) -> Bool {
                let frame = view.convert(view.bounds, to: content)
                return frame.maxX <= content.bounds.minX || frame.minX >= content.bounds.maxX
            }
            func walk(_ view: NSView) {
                if let control = view as? NSControl, !control.refusesFirstResponder, control.acceptsFirstResponder, past(control) {
                    control.refusesFirstResponder = true
                    given.unfocusable.append(control)
                }
                view.subviews.forEach(walk)
            }
            walk(content)
            if let view = window.firstResponder as? NSView, view.window === window, past(view) { window.makeFirstResponder(nil) }
        }
    }

    /// Lays out and draws the slide's end before its spring starts: that work, done later, ran on the spring's time, and the
    /// first frame that moved was already well on its way.
    private func finishLayout() {
        for window in NSApp.windows where window.isVisible { window.contentView?.layoutSubtreeIfNeeded() }
        CATransaction.flush()
    }

    private func finishCover() {
        cover?.slide.end(0)
        guard coverSliding else { return }
        coverSliding = false
        PanelDrag.slides -= 1
    }

    private func finish() {
        slides.end(place)
        // Closing was turned around: the Session is covered again.
        if open, let cover, cover.covering, !coverSliding { cover.settled = true }
        if keeps, !open {
            let this = slide
            DispatchQueue.main.async { if this == slide { Self.dropFocusPastEdge(given) } }
        }
        guard sliding else { return }
        sliding = false
        PanelDrag.slides -= 1
    }
}

/// A resize handle `grab` wide (a panel's leading gap; the Files panel's tree divider, `spacing.s` by default):
/// dragging it away from the panel (`edge`: which of the panel's edges it's on) widens the panel, within `range`, and the width is the caller's (usually remembered in `@AppStorage`).
public struct PanelResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let grab: CGFloat?
    let edge: HorizontalEdge
    @Environment(\.theme) private var theme
    @State private var dragStart: Double?
    /// Resets when the drag ends or is cancelled, so `PanelDrag` always ends.
    @GestureState private var dragging = false

    public init(width: Binding<Double>, range: ClosedRange<Double>, grab: CGFloat? = nil, edge: HorizontalEdge = .leading) {
        _width = width
        self.range = range
        self.grab = grab
        self.edge = edge
    }

    public var body: some View {
        Color.clear.frame(width: grab ?? theme.spacing.s)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { g in
                    PanelDrag.dragging = true
                    let start = dragStart ?? width
                    dragStart = start
                    width = min(max(start + (edge == .leading ? -g.translation.width : g.translation.width), range.lowerBound), range.upperBound)
                }
                .onEnded { _ in dragStart = nil })
            .onChange(of: dragging) { _, now in
                guard !now else { return }
                dragStart = nil
                PanelDrag.dragging = false
            }
            .accessibilityHidden(true)
    }
}

/// The system sidebar's material: behind the sidebar and the bars beside it in the system style.
public struct SidebarMaterial: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Rounds the top leading corner of what's beside the sidebar, under its bar. It belongs to the place, not to a panel, so
/// whichever panel is there has it: the Session's, or one maximized over it. It's the part of the square outside a rounded
/// corner, drawn over the panel in the bar's color: nothing is clipped, so scroll views need no mask.
private struct DetailCorner: View {
    @Environment(\.theme) private var theme
    @Environment(ToggleState.self) private var toggles

    var body: some View {
        // Ink only: the system sidebar's material has no flat color to fill it with.
        if theme.surface == .ink {
            let sidebar = toggles.sidebarSlides, radius = theme.radius.medium
            Outside(radius: radius).fill(theme.palette.color(\.sidebar), style: FillStyle(eoFill: true))
                .frame(width: radius * 2, height: radius * 2)
                .offset(y: ContentPanelMetrics.barHeight)
                .modifier(SlidesWithPanels(sidebar, travel: -sidebar.distance))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private struct Outside: Shape {
        let radius: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            path.addPath(UnevenRoundedRectangle(topLeadingRadius: radius, style: .continuous).path(in: rect))
            return path
        }
    }
}

/// `sidebar` (ADR 0192): the sidebar, a panel like those on the other side of the Session, and the rest of the window.
/// Both run to the window's top edge: each panel's own bar is the hidden title bar's strip.
struct SidebarContainer: View {
    let sidebar: LayoutView
    let detail: LayoutView
    /// Shown beside the detail while the sidebar is hidden (ADR 0101).
    let rail: LayoutView?
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme
    @AppStorage("sidebarWidth") private var width: Double = 280

    static let range: ClosedRange<Double> = 220...480

    var body: some View {
        PanelRow(spacing: 0) {
            SlidingPanel(edge: .leading, open: toggles.sidebarVisible, width: 0...width, keeps: true) {
                sidebar
                    .frame(minWidth: 0, maxWidth: width)  // narrower when the window is
                    .background { if theme.surface == .system { SidebarMaterial() } }
                    .overlay(alignment: .trailing) {
                        PanelResizeHandle(width: $width, range: Self.range, grab: theme.spacing.panelGrab, edge: .trailing)
                            .offset(x: theme.spacing.panelGrab / 2)
                    }
            }
            .zIndex(1)  // over what the Session's panel draws under it during a slide
            HStack(spacing: 0) {
                if !toggles.sidebarVisible, let rail { rail }
                detail.overlay(alignment: .topLeading) { DetailCorner() }
            }
            .panelWidth(ContentPanelMetrics.minWidth...CGFloat.infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}
