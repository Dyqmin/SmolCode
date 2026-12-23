import AppKit
import SwiftUI
import Testing
@testable import Layouts

/// `PanelRow` (ADR 0112): bounded panels get their width first, the Session's panel the rest, and a panel that
/// gives its range (`panelWidth`) is laid out only at the width it gets, not measured at no width and unlimited width.
struct PanelRowTests {
    /// Records the widths its content is asked about.
    private final class Asked: @unchecked Sendable {
        var widths: [CGFloat?] = []
        var placed: CGFloat = 0; var x: CGFloat = 0
    }
    private struct Probe: Layout {
        let asked: Asked
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            asked.widths.append(proposal.width)
            return CGSize(width: proposal.width ?? 10, height: proposal.height ?? 10)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            asked.placed = bounds.width
            asked.x = bounds.minX
        }
    }

    @MainActor @Test func panelsGetTheirWidthsWithoutBeingMeasured() async throws {
        let asked = [Asked(), Asked(), Asked()]
        let row = PanelRow(spacing: 10) {
            Probe(asked: asked[0]) { Color.clear }.frame(minWidth: 360).panelWidth(360...CGFloat.infinity)
            Probe(asked: asked[1]) { Color.clear }.frame(minWidth: 0, maxWidth: 300)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in }  // as the Files panel has
                .panelWidth(0...300)
            Probe(asked: asked[2]) { Color.clear }.frame(width: 200).panelWidth(200...200)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: row.frame(width: 1000, height: 300))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.map(\.placed) == [480, 300, 200])
        // Narrower: the Files-like panel gives way down to its minimum before the Session's goes under 360.
        window.contentView = NSHostingView(rootView: row.frame(width: 700, height: 300))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.map(\.placed) == [360, 120, 200])
        for a in asked {
            #expect(!a.widths.contains { $0 == 0 || $0 == .infinity }, "measured at \(a.widths)")
        }
    }
    /// Side panels all report 0…their width (ADR 0193): the row never overflows, and what one needs to be of use comes
    /// before an even share that would leave both useless.
    @MainActor @Test(arguments: [(1500, [440, 640, 420]), (820, [360, 90, 370]), (600, [360, 120, 120]),
                                 (360, [360, 0, 0])] as [(Double, [CGFloat])])
    func sidePanelsGiveWayInANarrowRow(width: Double, expected: [CGFloat]) async throws {
        let asked = [Asked(), Asked(), Asked()]
        let row = PanelRow(spacing: 0) {
            Probe(asked: asked[0]) { Color.clear }.panelWidth(360...CGFloat.infinity)
            Probe(asked: asked[1]) { Color.clear }.panelWidth(0...640, usable: 280)
            Probe(asked: asked[2]) { Color.clear }.panelWidth(0...420, usable: 280)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: row.frame(width: width, height: 300))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.map(\.placed) == expected)
    }

    /// A panel sliding out (ADR 0201) keeps its width, past the edge, while the Session has the whole row.
    @MainActor @Test func aLeavingPanelTakesNoRoom() async throws {
        let asked = [Asked(), Asked(), Asked()]
        let row = PanelRow(spacing: 0) {
            Probe(asked: asked[0]) { Color.clear }.panelWidth(0...280).layoutValue(key: PanelLeaving.self, value: .init(width: 280, edge: .leading))
            Probe(asked: asked[1]) { Color.clear }.panelWidth(360...CGFloat.infinity)
            Probe(asked: asked[2]) { Color.clear }.panelWidth(0...640, usable: 280).layoutValue(key: PanelLeaving.self, value: .init(width: 500, edge: .trailing))
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: row.frame(width: 1000, height: 300))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.map(\.placed) == [280, 1000, 500])
        #expect(asked.map(\.x) == [-280, 0, 1000])
    }

    /// Under a maximized panel (ADR 0201) the Session keeps its width while others slide, and takes the row's after.
    @MainActor @Test(arguments: [(420, 420), (nil, 1000)] as [(CGFloat?, CGFloat)])
    func aCoveredPanelKeepsItsWidthDuringASlide(kept: CGFloat?, expected: CGFloat) async throws {
        let asked = Asked()
        let row = PanelRow(spacing: 0) {
            Probe(asked: asked) { Color.clear }.panelWidth(360...CGFloat.infinity)
                .layoutValue(key: PanelCoveringKey.self, value: .covered(width: kept))
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: row.frame(width: 1000, height: 300))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.placed == expected)
    }
}
