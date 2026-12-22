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
/// the spring (ADRs 0191, 0192), at its final width throughout. It's open from the start when it first appears that way (launch, another
/// Session): no slide.
public struct SlidingPanel<Content: View>: View {
    /// The window's edge it slides from.
    let edge: HorizontalEdge
    let open: Bool
    let width: ClosedRange<CGFloat>
    /// The width it needs to be of use (`PanelRow`).
    let usable: CGFloat
    @ViewBuilder let content: Content
    /// Its place among the panels at that edge, leading first: where the Layout has it.
    @Environment(\.panelPlace) private var place
    @Environment(\.theme) private var theme
    @Environment(MotionSettings.self) private var motion
    @Environment(ToggleState.self) private var toggles
    /// Still drawn while it slides out.
    @State private var shown: Bool
    /// Counts slides, so the end of one that was turned around does nothing.
    @State private var slide = 0
    @State private var sliding = false
    /// The width the row gives it, which may be less than it asks for. Not observed: only the next slide reads it.
    @State private var given = Given()

    private final class Given { var width: CGFloat? }

    public init(edge: HorizontalEdge = .trailing, open: Bool, width: ClosedRange<CGFloat>, usable: CGFloat = 0,
                @ViewBuilder content: () -> Content) {
        self.edge = edge
        self.open = open
        self.width = width
        self.usable = usable
        self.content = content()
        _shown = State(initialValue: open)
    }

    private var slides: PanelSlides { edge == .trailing ? toggles.slides : toggles.sidebarSlides }

    public var body: some View {
        if open || shown {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                    given.width = $0
                    slides.measured(place, width: $0)
                }
                .modifier(PanelShift(shift: slides.shift(from: place), distance: slides.distance,
                                     travel: edge == .trailing ? slides.distance : -slides.distance))
                .allowsHitTesting(open)
                .onChange(of: open, initial: true) { if open != shown || sliding { move() } }
                .onDisappear { finish() }
                .panelWidth(width, usable: usable)
        }
    }

    private func move() {
        slide += 1
        let this = slide, open = open, slides = slides
        shown = true
        guard let spring = theme.spring.animation(reduceMotion: motion.reduceMotion) else {
            finish()
            shown = open
            return
        }
        // Closing, it travels the width it has: in a narrow window that's not the one it asks for.
        slides.begin(place, width: open ? width.upperBound : given.width ?? width.upperBound, open: open)
        if !sliding { sliding = true; PanelDrag.slides += 1 }
        // After the pass that adds the panel, whose cost would eat the first frames.
        DispatchQueue.main.async {
            guard this == slide else { return }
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

    private func finish() {
        slides.end(place)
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
            SlidingPanel(edge: .leading, open: toggles.sidebarVisible, width: 0...width) {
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
                detail
            }
            .panelWidth(ContentPanelMetrics.minWidth...CGFloat.infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}
