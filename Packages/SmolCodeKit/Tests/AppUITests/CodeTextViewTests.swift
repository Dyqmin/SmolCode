import AppKit
import Highlighting
import SwiftUI
import Testing
@testable import AppUI

/// The viewer's syntax colours are worked out while drawing (`SpanColors`), not stored in the text.
@MainActor
struct CodeTextViewColorTests {
    static let text = (0..<400).map { "export const value\($0): string = `item ${index}` + \"x\"; // line \($0)\n" }.joined()

    static func spans() throws -> PackedSpans {
        Highlighter.shared.packedSpans(for: text, language: try #require(CodeLanguage("typescript")))
    }

    /// Every offset gets its span's colour and range, or the gap's (nil), in drawing's order and in any order.
    @Test func lookupMatchesTheSpans() throws {
        let spans = try Self.spans()
        let length = (Self.text as NSString).length
        // What each offset should get, from reading the spans in order.
        var expected = [(color: NSColor?, range: NSRange)](repeating: (nil, NSRange(location: 0, length: length)), count: length)
        var previousEnd = 0
        for span in spans {
            let gap = NSRange(location: previousEnd, length: span.range.location - previousEnd)
            for i in gap.location..<NSMaxRange(gap) { expected[i] = (nil, gap) }
            let color = SyntaxPalette.nsColor(for: span.name, scope: .code)
            for i in span.range.location..<NSMaxRange(span.range) { expected[i] = (color, span.range) }
            previousEnd = NSMaxRange(span.range)
        }
        for i in previousEnd..<length { expected[i] = (nil, NSRange(location: previousEnd, length: length - previousEnd)) }
        #expect(spans.count > 64 * 10)  // several checkpoints

        let colors = SpanColors(spans)
        var offsets = Array(0..<length)
        for order in 0..<2 {
            if order == 1 { offsets.shuffle() }
            var mismatches = 0
            for i in offsets {
                let run = colors.run(at: i, length: length)
                if run.range != expected[i].range || run.color !== expected[i].color { mismatches += 1 }
            }
            #expect(mismatches == 0, "order \(order)")
        }
    }

    /// The text view draws the colours: the coloured text has saturated pixels, the plain text none.
    @Test func drawsTheColours() async throws {
        func saturatedPixels(_ spans: PackedSpans?) async throws -> Int {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: CodeTextView(id: "a.ts", version: 1, text: Self.text, spans: spans)
                .frame(width: 500, height: 300))
            window.orderFrontRegardless()
            defer { window.close() }
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
            window.displayIfNeeded()
            func scrollView(in view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                return view.subviews.lazy.compactMap(scrollView).first
            }
            let scroll = try #require(scrollView(in: window.contentView!))
            let textView = try #require(scroll.documentView as? NSTextView)
            let rect = textView.visibleRect
            let bitmap = try #require(textView.bitmapImageRepForCachingDisplay(in: rect))
            textView.cacheDisplay(in: rect, to: bitmap)
            var saturated = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let channels = [c.redComponent, c.greenComponent, c.blueComponent]
                    if c.alphaComponent > 0.5, channels.max()! - channels.min()! > 0.3 { saturated += 1 }
                }
            }
            return saturated
        }
        #expect(try await saturatedPixels(nil) == 0)
        #expect(try await saturatedPixels(Self.spans()) > 100)
    }
}

/// Resizing the viewer.
@MainActor
struct CodeTextViewResizeTests {
    /// AppKit keeps the first visible line at the top through a resize, which at the top of a file scrolled the room above
    /// line 1 away.
    @Test func theTopStaysAtTheTop() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = { (width: CGFloat) in
            CodeTextView(id: "a.ts", version: 1, text: CodeTextViewColorTests.text, spans: nil).frame(width: width, height: 300)
        }
        let host = NSHostingView(rootView: view(500))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func scroll(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap { scroll(in: $0) }.first
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let clip = try #require(scroll(in: host)?.contentView)
        #expect(clip.bounds.minY == 0)
        for width in [800.0, 400, 900] {
            host.rootView = view(width)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            #expect(clip.bounds.minY == 0, "at \(width)")
        }
        // Scrolled down, the line at the top stays.
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 1000))
        host.rootView = view(500)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        #expect(clip.bounds.minY > 500)
    }
}
