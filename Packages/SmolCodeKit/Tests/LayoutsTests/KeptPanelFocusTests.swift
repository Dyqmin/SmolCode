import AppKit
import SwiftUI
import Testing
@testable import Layouts

/// A kept panel (ADR 0201) is past the window's edge while closed: Tab must not get into it.
@MainActor struct KeptPanelFocusTests {
    private struct Row: View {
        let toggles: ToggleState
        var body: some View {
            PanelRow(spacing: 0) {
                SlidingPanel(edge: .leading, open: toggles.sidebarVisible, width: 0...200, keeps: true) {
                    List(0..<5, id: \.self, selection: .constant(Int?.none)) { Text("Row \($0)") }
                }
                TextField("Message", text: .constant("")).panelWidth(100...CGFloat.infinity)
            }
            .environment(toggles).environment(MotionSettings())
        }
    }

    /// Views Tab can go to whose frame is past the window's leading edge.
    private func reachablePastEdge(_ window: NSWindow) -> [String] {
        window.recalculateKeyViewLoop()
        guard let content = window.contentView else { return [] }
        var found: [String] = []
        func walk(_ v: NSView) {
            let f = v.convert(v.bounds, to: content)
            if v.canBecomeKeyView, f.width > 0, f.maxX <= 0 { found.append("\(type(of: v))") }
            v.subviews.forEach(walk)
        }
        walk(content)
        return found
    }

    @Test func tabSkipsAClosedKeptPanel() async throws {
        let toggles = ToggleState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Row(toggles: toggles))
        window.contentView?.layoutSubtreeIfNeeded()
        toggles.sidebarVisible = false
        try await Task.sleep(for: .milliseconds(900))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(reachablePastEdge(window) == [])
        toggles.sidebarVisible = true
        try await Task.sleep(for: .milliseconds(900))
        #expect(tables(in: window).allSatisfy { !$0.refusesFirstResponder && $0.canBecomeKeyView })
    }

    private func tables(in window: NSWindow) -> [NSTableView] {
        func walk(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(walk) }
        let found = window.contentView.map(walk) ?? []
        #expect(!found.isEmpty)
        return found
    }
}
