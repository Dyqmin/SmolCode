import AppKit
import Layouts
import SwiftUI
import Testing
@testable import AppUI

/// The code view with a diff of many separate changes, hosted in a window (`CodeTextView`, ADR 0145).
@MainActor
struct CodeTextViewDiffTests {
    @Observable final class Shown {
        var text = ""
        var width: CGFloat = 500
        var diff: LineChanges?
    }

    private struct Host: View {
        let shown: Shown
        var body: some View {
            CodeTextView(id: "a.ts", version: 1, text: shown.text, spans: nil, diff: shown.diff)
                .frame(width: shown.width, height: 600)
                .frame(width: 1000, alignment: .leading)
                .environment(\.theme, Theme.default.resolved(tone: .light))
        }
    }

    private func open(_ shown: Shown) throws -> (NSWindow, NSScrollView, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(shown: shown))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
        let scroll = try #require(find(window.contentView!))
        return (window, scroll, try #require(scroll.documentView as? NSTextView))
    }

    private static let long = String(repeating: "word ", count: 30)

    private func bigDiff() -> (String, LineChanges) {
        let text = (0..<6000).map { "\($0) \(Self.long)\n" }.joined()
        var diff = LineChanges()
        for line in stride(from: 0, to: 6000, by: 6) { diff.removed[line] = ["\(line) old \(Self.long)"] }
        return (text, diff)
    }

    /// A width change measures the removed lines near the view, not all of them.
    @Test func aWidthChangeMeasuresOnlyWhatIsLaidOut() async throws {
        let shown = Shown()
        (shown.text, shown.diff) = bigDiff()
        let (window, _, _) = try open(shown)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let before = RemovedLines.measurements
        shown.width = 900
        try await Task.sleep(for: .milliseconds(1))
        window.layoutIfNeeded()
        window.displayIfNeeded()
        #expect(RemovedLines.measurements - before < 200)
    }

    /// Whatever the width went through, the text is as tall as its lines and the removed ones wrapped at that width.
    @Test func theRoomIsExactAfterWidthChanges() async throws {
        func height(_ widths: [CGFloat]) async throws -> CGFloat {
            let shown = Shown()
            shown.text = (0..<300).map { "\($0) \(Self.long)\n" }.joined()
            var diff = LineChanges()
            for line in stride(from: 0, to: 300, by: 3) { diff.removed[line] = ["\(line) old \(Self.long)"] }
            shown.diff = diff
            shown.width = widths[0]
            let (window, _, text) = try open(shown)
            defer { window.close() }
            for width in widths {
                shown.width = width
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
            }
            text.layoutManager!.ensureLayout(for: text.textContainer!)
            return text.layoutManager!.usedRect(for: text.textContainer!).height
        }
        let direct = try await height([800]), after = try await height([500, 900, 800])
        #expect(direct == after)
        let narrow = try await height([500])
        #expect(narrow > direct)
    }
}
