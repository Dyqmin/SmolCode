import AppKit
import SwiftUI

/// A panel resize handle being dragged. To AppKit that isn't a live resize (`inLiveResize` stays false), so views
/// that measure by width (the transcript) check `isActive` too and finish their work on `didEnd`, as they do on
/// `NSWindow.didEndLiveResizeNotification` (ADR 0157).
@MainActor public enum PanelDrag {
    public static var isActive: Bool { dragging || slides > 0 }
    public static let didEnd = Notification.Name("PanelDragDidEnd")
    static internal(set) var dragging = false { didSet { ended(from: oldValue || slides > 0) } }
    /// Shells whose panels slide in or out now (`PanelShell`): a changing width, like a drag.
    static internal(set) var slides = 0 { didSet { ended(from: dragging || oldValue > 0) } }

    private static func ended(from wasActive: Bool) {
        if wasActive, !isActive { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// A resize handle inside a pane, `grab` wide (the Files tab's tree divider, `spacing.s` by default); the panes' own are the shell's:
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
struct DetailCorner: View {
    @Environment(\.theme) private var theme

    var body: some View {
        // Ink only: the system sidebar's material has no flat color to fill it with.
        if theme.surface == .ink {
            let radius = theme.radius.medium
            Outside(radius: radius).fill(theme.palette.color(\.sidebar), style: FillStyle(eoFill: true))
                .frame(width: radius * 2, height: radius * 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
