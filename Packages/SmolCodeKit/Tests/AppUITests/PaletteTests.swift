import AppKit
import Foundation
import Testing
@testable import AppUI
@testable import Layouts

struct PaletteTests {
    @Test func usageBarsStayNeutralThenTurnAmberThenRed() {
        #expect(UsageLevel(0) == .neutral && UsageLevel(0.59) == .neutral)
        #expect(UsageLevel(0.6) == .high && UsageLevel(0.84) == .high)
        #expect(UsageLevel(0.85) == .critical && UsageLevel(1.2) == .critical)
    }

    @Test func inlineCodeSpansAreMarkedAndLinksUnderlined() {
        guard case .paragraph(let s) = MarkdownBlocks.parse("Run `npm test` or see [docs](https://example.com).").first else {
            Issue.record("not a paragraph"); return
        }
        let code = s.runs[\.inlinePresentationIntent].filter { $0.0?.contains(.code) == true }.map { String(s[$0.1].characters) }
        #expect(code == ["npm test"])
        let link = s.runs[\.link].first { $0.0 != nil }
        #expect(link.map { s[$0.1].underlineStyle } == .single)
    }

    /// "144." is an empty list item in Markdown: an answer that is only a number must not vanish.
    @Test func aNumberWithADotIsNotLost() {
        func items(_ text: String) -> [String] {
            MarkdownBlocks.parse(text).map { if case .listItem(let d, let m, let t) = $0 { "\(d) \(m) \(String(t.characters))" } else { "?" } }
        }
        #expect(items("1. Lisbon.\n2. 144.") == ["0 1. Lisbon.", "0 2. 144."])
        #expect(items("144.") == ["0 144. "])
        #expect(items("- one\n-\n- 3. 4.") == ["0 • one", "0 • ", "0 • 3. 4."])
        #expect(items("1. one\n   - inner") == ["0 1. one", "1 • inner"])
    }

    @Test func paletteDecodesLenientlyAndReadsHex() throws {
        let theme = try JSONDecoder().decode(Theme.self, from: Data(##"{"palette": {"accent": "#FF0000"}}"##.utf8))
        #expect(theme.palette.accent == "#FF0000")
        #expect(theme.palette.window == Palette().window)
        let c = NSColor(hex: "#141416")
        #expect(abs(c.redComponent - 0x14 / 255.0) < 0.001 && abs(c.blueComponent - 0x16 / 255.0) < 0.001)
        #expect(NSColor(hex: "nope") == NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
    }
}
