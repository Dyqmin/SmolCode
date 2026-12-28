import AppCore
import AppKit
import SwiftUI
import Testing
@testable import Layouts

/// Where the panes go (ADRs 0112, 0193, 0202).
struct PanelFramesTests {
    private func frames(_ width: CGFloat, sidebar: Bool? = nil, _ sides: PanelFrames.Side...) -> PanelFrames {
        PanelFrames(width: width, sidebar: sidebar.map { .init(open: $0, width: 280) }, sides: sides)
    }

    /// Edges dragged to a fraction of a point, and two panels sharing an odd rest: every pane still starts on a pixel.
    @Test(arguments: [1218, 1100, 901] as [CGFloat])
    func panesStartOnWholePoints(width: CGFloat) {
        let f = PanelFrames(width: width, sidebar: .init(open: true, width: 303.972),
                            sides: [.init(open: true, width: 340.41, usable: 180.5), .init(open: true, width: 298.7, usable: 180.5)])
        for x in [f.session.x, f.session.end] + f.sides.flatMap({ [$0.x, $0.end] }) { #expect(x == x.rounded()) }
        #expect(f.sides.last?.end == width)
    }

    /// The row never overflows, and what a panel needs to be of use comes before an even share that would leave both useless.
    @Test(arguments: [(1500, [440, 640, 420]), (820, [360, 90, 370]), (600, [360, 120, 120]), (360, [360, 0, 0])] as [(CGFloat, [CGFloat])])
    func sidePanelsGiveWayInANarrowRow(width: CGFloat, expected: [CGFloat]) {
        let f = frames(width, .init(open: true, width: 640, usable: 280), .init(open: true, width: 420, usable: 280))
        #expect([f.session.width] + f.sides.map(\.width) == expected)
        #expect(f.sides.last?.end == width)
    }

    @Test func aClosedPanelIsPastItsEdgeAndTakesNoRoom() {
        let f = frames(1000, sidebar: false, .init(open: false, width: 500))
        #expect(f.sidebar == .init(x: -280, width: 280))
        #expect(f.session == .init(x: 0, width: 1000))
        #expect(f.sides == [.init(x: 1000, width: 500)])
    }

    @Test func aMaximizedPanelLiesOverTheSessionToo() {
        let f = frames(1400, sidebar: true, .init(open: true, width: 500, covers: true))
        #expect(f.session == .init(x: 280, width: 620))
        #expect(f.sides == [.init(x: 280, width: 1120)])
    }
}

/// The AppKit shell (ADR 0202), with a real window.
@MainActor @Suite(.serialized) struct PanelShellTests {
    private let toggles = ToggleState()
    private let window: NSWindow
    private var shell: PanelShellView { find(window.contentView!)! }

    /// Views the tests look for in the panes.
    private struct Mark: NSViewRepresentable {
        let name: String
        func makeNSView(context: Context) -> NSView { let v = NSView(); v.identifier = .init(name); return v }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    init() {
        let registry = ComponentRegistry()
        registry.register(.sessionList, title: "Sessions") { _ in
            List(0..<5, id: \.self, selection: .constant(Int?.none)) { Text("Row \($0)") }.background { Mark(name: "list") }
        }
        registry.register(.transcript, title: "Transcript") { _ in
            VStack {
                HStack { Spacer(); SlideAnchor { Mark(name: "trailing").frame(width: 20, height: 20) } }
                Mark(name: "session")
            }
        }
        registry.register(.sidePane, title: "Pane", sidePanel: SidePanelSpec(defaultWidth: 300, range: 200...600)) { _ in Mark(name: "pane") }
        let node = LayoutNode.sidebar(sidebar: .component(.sessionList, params: [:]),
                                      detail: .stack(axis: .horizontal, children: [.component(.transcript, params: [:]), .component(.sidePane, params: [:])],
                                                     spacing: nil, padding: nil), rail: nil)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LayoutView(node: node, registry: registry)
            .environment(toggles).environment(MotionSettings(reduceMotion: false)))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
    }

    private func find<V: NSView>(_ view: NSView, _ match: (V) -> Bool = { _ in true }) -> V? {
        if let v = view as? V, match(v) { return v }
        for s in view.subviews { if let v = find(s, match) { return v } }
        return nil
    }
    private func mark(_ name: String) -> NSView? { find(window.contentView!) { $0.identifier?.rawValue == name } }
    private func span(_ name: String) -> [CGFloat]? { mark(name).map { let f = shell.convert($0.bounds, from: $0); return [f.minX, f.maxX] } }
    private func settle() async throws { try await Task.sleep(for: .milliseconds(600)); window.layoutIfNeeded() }
    private func turn() async throws { try await Task.sleep(for: .milliseconds(60)); window.layoutIfNeeded() }

    @Test func panesAreWhereTheyShouldBe() async throws {
        defer { window.close() }
        try await turn()
        let sidebar = try #require(span("list"))[1]
        #expect(span("session") == [sidebar, 1200] && mark("pane") == nil)
        toggles.sidePane.show(.filesPanel)
        try await settle()
        let pane = try #require(span("pane"))
        #expect(pane[1] == 1200 && span("session") == [sidebar, pane[0]])
        toggles.sidePane.cover.toggle()
        try await settle()
        #expect(span("pane") == [sidebar, 1200] && toggles.sidePane.cover.settled)
        #expect(mark("session")?.isHiddenOrHasHiddenAncestor == true)
        toggles.sidePane.cover.toggle()
        try await settle()
        #expect(span("pane") == pane && mark("session")?.isHiddenOrHasHiddenAncestor == false)
        // Closed while maximized: gone, and at its own width the next time.
        toggles.sidePane.cover.toggle()
        try await settle()
        toggles.sidePane.closePane()
        try await settle()
        #expect(mark("pane") == nil && !toggles.sidePane.cover.wanted && mark("session")?.isHiddenOrHasHiddenAncestor == false)
        #expect(!shell.sliding && !PanelDrag.isActive)
    }

    /// A slide starts with the layout of its end, and an anchor at the trailing edge doesn't move on screen.
    @Test func aSlideOnlyMovesWhatsLaidOut() async throws {
        defer { window.close() }
        try await turn()
        let sidebar = try #require(span("list"))[1]
        toggles.sidebarVisible = false
        try await turn()
        #expect(shell.sliding && span("session") == [0, 1200])
        let anchor: SlideAnchorView = try #require(find(shell))
        func from(_ view: NSView?) -> CGFloat? { ((view?.layer?.animation(forKey: "panelSlide") as? CABasicAnimation)?.fromValue as? CGFloat) }
        var host = anchor.superview
        while let h = host, h.superview !== shell { host = h.superview }
        #expect(from(host) == sidebar && from(anchor) == -sidebar)
        try await settle()
        #expect(!shell.sliding && host?.layer?.animation(forKey: "panelSlide") == nil)
    }

    @Test func draggingAHandleResizesWithinTheRange() async throws {
        defer { window.close(); UserDefaults.standard.removeObject(forKey: "sidebarWidth") }
        try await turn()
        let start = try #require(span("list"))[1]
        let handle: PanelHandle = try #require(find(shell) { (h: PanelHandle) in !h.isHidden && h.frame.midX == start })
        func send(_ type: NSEvent.EventType, _ x: CGFloat) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 100), modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: handle.mouseDown(with: event)
            case .leftMouseDragged: handle.mouseDragged(with: event)
            default: handle.mouseUp(with: event)
            }
            window.layoutIfNeeded()
        }
        try send(.leftMouseDown, start + 2)
        #expect(PanelDrag.isActive)
        try send(.leftMouseDragged, start + 52)
        #expect(span("list")?[1] == start + 50 && span("session")?[0] == start + 50)
        try send(.leftMouseDragged, 1100)
        #expect(span("list")?[1] == 480)
        try send(.leftMouseUp, 1100)
        #expect(!PanelDrag.isActive && UserDefaults.standard.double(forKey: "sidebarWidth") == 480)
    }

    /// Tab must not get into a closed sidebar, whose views stay.
    @Test func aClosedSidebarIsHiddenAndKept() async throws {
        defer { window.close() }
        try await turn()
        let table: NSTableView = try #require(find(shell))
        window.makeFirstResponder(table)
        toggles.sidebarVisible = false
        try await settle()
        #expect(window.firstResponder !== table && !table.canBecomeKeyView)
        toggles.sidebarVisible = true
        try await settle()
        let after: NSTableView? = find(shell)
        #expect(after === table && table.canBecomeKeyView)
    }

    /// Turned around midway, the end of the first slide does nothing.
    @Test func turningAroundEndsWhereItWasTurnedTo() async throws {
        defer { window.close() }
        try await turn()
        let before = span("session")
        toggles.sidebarVisible = false
        try await turn()
        toggles.sidebarVisible = true
        try await turn()
        #expect(shell.sliding)
        try await settle()
        #expect(span("session") == before && mark("list")?.isHiddenOrHasHiddenAncestor == false && !PanelDrag.isActive)
    }
}

/// What a `SlideAnchor` hands down to its content.
@MainActor struct HandedDownEnvironmentTests {
    private struct Probe: View {
        @Environment(\.accessibilityEnabled) private var accessibility
        @Environment(\.lineLimit) private var lineLimit
        let seen: (Bool, Int?) -> Void
        var body: some View {
            let _ = seen(accessibility, lineLimit)
            Color.clear
        }
    }

    /// Accessibility comes on after the first render, in each hosting view: a copied "off" kept the bar's title and buttons from
    /// VoiceOver.
    @Test func accessibilityStaysTheHostingViewsOwn() {
        var outer = EnvironmentValues(), seen: (Bool, Int?)?
        outer.accessibilityEnabled = false
        outer.lineLimit = 7
        let host = NSHostingView(rootView: Probe { seen = ($0, $1) }.environment(handedDownFrom: outer).environment(\.accessibilityEnabled, true))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        host.layoutSubtreeIfNeeded()
        #expect(seen?.0 == true && seen?.1 == 7)
    }
}
