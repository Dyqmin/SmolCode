import AppKit
import Layouts

/// The transcript's scroll view. It runs under the floating header and composer (top and bottom content insets) and
/// keeps its readable column clear of the aside card (ADR 0103) with a trailing content inset: the column's shift at
/// the scroll view's own width (`AsideRoom.columnShift`), worked out each time it tiles, so a resize sets the inset and
/// lays the table out once. The scroller stays at the edge.
final class TranscriptScrollView: PanelScrollView {
    var floating = FloatingInsets() { didSet { if floating != oldValue { tile() } } }
    var theme = Theme.default { didSet { if theme != oldValue { tile() } } }
    /// Called when a tile is done, the table at its final width (`Coordinator.scrollViewDidTile`).
    var didTile: (@MainActor () -> Void)?
    var didHide: (@MainActor () -> Void)?
    /// The transcript whose rows the table shows, and how many (`SwitchBench`).
    var shown: (transcript: ObjectIdentifier, rows: Int)?
    /// Inside a tile the clip view takes its new frame before its new insets, so the table first passes through a width it
    /// doesn't keep: the new frame less the old insets (776 → 146 → 776 pt when the Files panel opens beside a wide
    /// Session, 776 → 771 → 776 on a 5 pt step of a live resize narrowing a wide window).
    var isTiling: Bool { tiling > 0 }
    private var tiling = 0
    private var applying = false

    override func viewDidHide() {
        super.viewDidHide()
        didHide?()
    }

    override func tile() {
        guard !applying else { return }  // the inset change below tiles once, after it
        tiling += 1
        defer {
            tiling -= 1
            if tiling == 0 { didTile?() }
        }
        let shift = AsideRoom.columnShift(width: frame.width, reserve: floating.trailing, theme: theme)
        // Never wider than the readable column with its margins, centered by the insets: above that width a resize
        // only moves the clip view's bounds, and no row is resized, laid out or moved (they re-centered on every
        // frame). Below it the table takes the width there is and its rows reflow. A legacy scroller (scroll bars always
        // shown, e.g. with a mouse attached) takes its width from the clip view, inside which the insets apply.
        let scroller = hasVerticalScroller && scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: verticalScroller?.controlSize ?? .regular, scrollerStyle: .legacy) : 0
        let room = frame.width - scroller - shift, column = theme.readableWidth + 2 * theme.spacing.xl
        let scale = window?.backingScaleFactor ?? 2
        let side = room > column ? ((room - column) / 2 * scale).rounded(.down) / scale : 0
        // Whole points: scrolled to the end over a composer 0.4 pt taller, the rows sat between two pixels.
        let edges = NSEdgeInsets(top: (floating.safeTop + floating.top + 8).rounded(.up), left: side, bottom: (floating.bottom + 8).rounded(.up),
                                 right: room > column ? room - column - side + shift : shift)
        if !NSEdgeInsetsEqual(edges, contentInsets) {
            applying = true
            contentInsets = edges
            // The scroller runs the panel's whole height (the content insets would shorten it to the space between the
            // floating cards and the composer).
            scrollerInsets = NSEdgeInsets(top: -edges.top, left: 0, bottom: -edges.bottom, right: -edges.right)
            applying = false
        }
        super.tile()
    }
}

extension NSWindow {
    /// As if the pointer had moved where it is: turning cursor rects back on, AppKit doesn't look what's under it, and it kept its
    /// look until it moved. Not with a menu or another window over this one there, nor while a selection is dragged out.
    func lookUnderPointer() {
        guard NSEvent.pressedMouseButtons == 0, NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == windowNumber,
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: mouseLocationOutsideOfEventStream, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        sendEvent(event)
    }
}
