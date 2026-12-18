import AppKit
import Layouts
import SwiftUI

extension View {
    /// A card that floats beside this view while `isPresented`, without a popover's arrow (ADR 0179): a borderless
    /// child panel that starts at the sidebar's edge and lines its first row up with this view, like the desktop app's
    /// PR list. The card brings its own environment (the panel is a window of its own) and its own hover handling.
    func hoverCard<Card: View>(isPresented: Bool, rows: Int = 1, @ViewBuilder card: () -> Card) -> some View {
        background(HoverCardAnchor(isPresented: isPresented, rows: rows, card: AnyView(card())))
    }
}

/// Places the card's panel from the view's place on screen; transparent to the pointer.
private struct HoverCardAnchor: NSViewRepresentable {
    let isPresented: Bool
    let rows: Int
    let card: AnyView

    func makeNSView(context: Context) -> HoverCardAnchorView { HoverCardAnchorView() }

    func updateNSView(_ view: HoverCardAnchorView, context: Context) {
        if isPresented { view.show(card, rows: rows) } else { view.hide() }
    }

    static func dismantleNSView(_ view: HoverCardAnchorView, coordinator: ()) { view.hide() }
}

final class HoverCardAnchorView: NSView {
    private var panel: NSPanel?
    private var host: FirstMouseHostingView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hide() }
    }

    func show(_ card: AnyView, rows: Int) {
        guard let window else { return }
        let panel = panel ?? makePanel()
        if let host { host.rootView = card } else {
            let host = FirstMouseHostingView(rootView: card)
            panel.contentView = host
            self.host = host
        }
        panel.appearance = window.effectiveAppearance
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let resized = panel.frame.size != size
        panel.setFrame(frame(for: size, rows: rows, in: window), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        // The window's shadow follows the card's rounded shape once it's drawn.
        if resized { DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() } }
    }

    func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        host = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                            defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        self.panel = panel
        return panel
    }

    /// Right of the sidebar (the scroll view this view sits in), else of this view; the first of `rows` equal rows
    /// level with this view; kept on the screen.
    private func frame(for size: NSSize, rows: Int, in window: NSWindow) -> NSRect {
        let gap = Theme.current.spacing.xs
        let anchor = window.convertToScreen(convert(bounds, to: nil))
        let edge = enclosingScrollView.map { window.convertToScreen($0.convert($0.bounds, to: nil)).maxX } ?? anchor.maxX
        let firstRow = size.height / CGFloat(2 * max(rows, 1))
        var origin = NSPoint(x: max(edge, anchor.maxX) + gap, y: anchor.midY + firstRow - size.height)
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(origin.x, screen.maxX - size.width)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        }
        return NSRect(origin: origin, size: size)
    }
}

/// Takes the first click, so a row opens with one click while the app's window stays key.
private final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
