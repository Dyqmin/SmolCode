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

    @Test func inlineCodeTellsPathsFromIdentifiers() {
        for path in ["AGENTS.md", ".github/copilot-instructions.md", "Sources/AppUI", "~/.claude", "App.swift"] {
            #expect(MarkdownBlocks.looksLikePath(path), "\(path)")
        }
        for code in ["npm run sync", "foo()", "Theme.default", "selectedSessionID", "--resume", "v1.2", "/", "x.Y"] {
            #expect(!MarkdownBlocks.looksLikePath(code), "\(code)")
        }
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
