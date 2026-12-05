import AppKit
import SwiftUI
import Foundation
import Testing
@testable import AppUI

/// Code comments from the Files panel (ADR 0114), in the desktop app's prompt text (cli-facts).
struct CodeCommentTests {
    private func comment(_ path: String, _ line: Int, _ code: String, _ text: String) -> CodeComment {
        CodeComment(path: path, line: line, code: code, text: text)
    }

    /// Byte for byte what the desktop app sent (CLI 2.1.335, 2026-12-05): two comments and no message.
    @Test func matchesTheDesktopAppsText() {
        let prompt = CodeCommentText.prompt("", commenting: [
            comment("tools/collect_assets.py", 14, "import sys", "Hmm very interesting"),
            comment("tools/collect_assets.py", 16, "ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))",
                    "this is also nice"),
        ])
        #expect(prompt == "In `tools/collect_assets.py` at line 14:\n```python\nimport sys\n```\nHmm very interesting\n\n"
            + "In `tools/collect_assets.py` at line 16:\n```python\nROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))\n```\n"
            + "this is also nice")
    }

    @Test func theMessageFollowsTheComments() {
        let prompt = CodeCommentText.prompt("  fix these  ", commenting: [comment("a.ts", 1, "let a = 1", "why?")])
        #expect(prompt == "In `a.ts` at line 1:\n```typescript\nlet a = 1\n```\nwhy?\n\nfix these")
        #expect(CodeCommentText.prompt("just text", commenting: []) == "just text")
    }

    @Test func fenceTagsByExtension() {
        #expect(CodeCommentText.fence(for: "x/main.swift") == "swift")
        #expect(CodeCommentText.fence(for: "a.PY") == "python")
        #expect(CodeCommentText.fence(for: "Makefile") == "")
    }

    @Test func linesAsInTheFile() {
        let text = "one\r\n  two\nthree"
        #expect(CodeCommentText.line(1, of: text) == "one")
        #expect(CodeCommentText.line(2, of: text) == "  two")
        #expect(CodeCommentText.line(3, of: text) == "three")
        #expect(CodeCommentText.line(4, of: text) == nil)
        #expect(CodeCommentText.line(0, of: text) == nil)
        #expect(CodeCommentText.line(2, of: "a\n") == "")
    }
}

/// The viewer's gutter + (ADR 0114): a click beside a line asks to comment on that line, also below a card.
@MainActor
struct CodeCommentGutterTests {
    @Test func clickingTheGutterNamesTheLineUnderIt() async throws {
        let text = (1...40).map { "line \($0)" }.joined(separator: "\n")
        var added: [Int] = []
        let comment = CodeComment(path: "a.txt", line: 3, code: "line 3", text: "a note")
        let view = CodeTextView(id: "a.txt", version: 1, text: text, spans: nil,
                                cards: [LineCard(id: "c", line: 3, view: AnyView(CommentCard(comment: comment, edit: {}, remove: {})))],
                                onAddComment: { added.append($0) })
            .frame(width: 400, height: 600)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))

        let scroll = try #require(find(NSScrollView.self, in: window.contentView!))
        let ruler = try #require(scroll.verticalRulerView as? LineNumberRuler)
        let textView = try #require(scroll.documentView as? NSTextView)
        let layout = try #require(textView.layoutManager)
        func click(line: Int) {
            let start = (text as NSString).range(of: "line \(line)\n").location
            let rect = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
            let inText = NSPoint(x: 0, y: rect.midY + textView.textContainerOrigin.y)
            let inWindow = textView.convert(inText, to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: inWindow, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                           pressure: 1)!
            ruler.mouseDown(with: event)
        }
        click(line: 2)
        click(line: 4)  // below the card on line 3
        click(line: 30)
        #expect(added == [2, 4, 30])

        // The card's own height pushed line 4 down: there's a gap after line 3's text.
        let line3 = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: (text as NSString).range(of: "line 3\n").location), effectiveRange: nil)
        let line4 = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: (text as NSString).range(of: "line 4\n").location), effectiveRange: nil)
        #expect(line4.minY - line3.maxY > 30)
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let v = view as? T { return v }
        for sub in view.subviews { if let v = find(type, in: sub) { return v } }
        return nil
    }
}
