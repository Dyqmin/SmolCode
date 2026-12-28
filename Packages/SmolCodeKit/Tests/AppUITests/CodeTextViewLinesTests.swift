import AppKit
import Layouts
import SwiftUI
import Testing
@testable import AppUI

/// What the code view puts between and over its lines, and where it scrolls, hosted in a window.
@MainActor
struct CodeTextViewLinesTests {
    @Observable final class Shown {
        var version = 1
        var text = (1...200).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var diff: LineChanges?
        var folds: LineFolds?
        var cards: [LineCard] = []
        var marks: [TextMark] = []
        var reveal: (line: Int, token: Int)?
        var attached: [(ClosedRange<Int>, String)] = []
    }

    private struct Host: View {
        let shown: Shown
        var body: some View {
            CodeTextView(id: "a.txt", version: shown.version, text: shown.text, spans: nil, cards: shown.cards, reveal: shown.reveal,
                         onAttach: { shown.attached.append(($0, $1)) }, marks: shown.marks, diff: shown.diff, folds: shown.folds)
                .frame(width: 500, height: 600)
                .environment(\.theme, Theme.default.resolved(tone: .light))
        }
    }

    private struct Opened {
        let window: NSWindow, scroll: NSScrollView, text: CodeNSTextView, layout: CodeLayoutManager
        var clip: NSClipView { scroll.contentView }

        /// A shown line's fragment, its text's top and bottom, in text view coordinates.
        @MainActor func line(_ line: String) -> NSRect {
            let at = (text.string as NSString).range(of: line + "\n").location
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at), effectiveRange: nil)
                .offsetBy(dx: 0, dy: text.textContainerOrigin.y)
        }
    }

    private func open(_ shown: Shown) async throws -> Opened {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(shown: shown))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
        let scroll = try #require(find(window.contentView!))
        let text = try #require(scroll.documentView as? CodeNSTextView)
        let opened = Opened(window: window, scroll: scroll, text: text, layout: try #require(text.layoutManager as? CodeLayoutManager))
        try await settle(opened)
        return opened
    }

    private func settle(_ opened: Opened) async throws {
        for _ in 0..<4 {
            opened.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        opened.window.layoutIfNeeded()
    }

    /// Under one line, top to bottom: its card, the lines removed after it, the fold's bar, then the next line's text.
    @Test func aCardRemovedLinesAndAFoldStackUnderTheirLine() async throws {
        let shown = Shown()
        shown.folds = LineFolds(changes: LineChanges(added: [99, 150]), lineCount: 200)  // lines 97–103 and 148–154
        shown.diff = LineChanges(added: [99], removed: [103: ["gone 1", "gone 2"]])
        shown.cards = [LineCard(id: "c", line: 103, view: AnyView(Color.red.frame(height: 50)))]
        let opened = try await open(shown)
        defer { opened.window.close() }

        let above = opened.line("line 102"), line = opened.line("line 103"), next = opened.line("line 148")
        let card = try #require(opened.text.subviews.first { !$0.isHidden && $0.frame.height == 50 }).frame
        let excluded = try #require(opened.layout.excluded)
        let frames: [NSRect] = excluded(line).filter { $0.minY > above.maxY && $0.maxY <= next.minY + 1 }.sorted { $0.minY < $1.minY }
        try #require(frames.count == 2)
        #expect(card.minY >= above.maxY + above.height, "under the line's own text")
        #expect(frames[0].minY >= card.maxY)
        #expect(abs(frames[0].height - 2 * RemovedLines.lineHeight) < 1)
        #expect(abs(frames[1].minY - frames[0].maxY) < 1)
        #expect(abs(frames[1].maxY - next.minY) < 1)

        // The card goes: what's under it moves up, and the text after it.
        shown.cards = []
        try await settle(opened)
        let without: [NSRect] = excluded(opened.line("line 103")).filter { $0.minY > above.maxY }
        #expect(without.count >= 2)
        #expect(opened.line("line 148").minY <= next.minY - 50)
        #expect(opened.line("line 102") == above)
    }

    /// A revealed line comes to the middle once for its token: scrolling away and updating again doesn't bring it back.
    @Test func aLineIsRevealedOncePerToken() async throws {
        let shown = Shown()
        shown.reveal = (120, 1)
        let opened = try await open(shown)
        defer { opened.window.close() }
        #expect(abs(opened.line("line 120").midY - opened.clip.bounds.midY) < 2)
        opened.clip.scroll(to: .zero)
        shown.marks = [TextMark(line: 2, range: 0..<4)]  // an update of something else
        try await settle(opened)
        #expect(opened.clip.bounds.minY < 1)
        shown.reveal = (120, 2)
        try await settle(opened)
        #expect(abs(opened.line("line 120").midY - opened.clip.bounds.midY) < 2)
    }

    /// The first jump comes while the text is laid out only as far as it was needed, and the text view is only as tall as that:
    /// held to that height, the line landed below the middle.
    @Test(arguments: [(60, true), (150, true), (198, false)])
    func theFirstJumpLandsInTheMiddle(line: Int, middle: Bool) async throws {
        let shown = Shown()
        shown.reveal = (line, 1)
        let opened = try await open(shown)
        defer { opened.window.close() }
        let at = opened.line("line \(line)")
        if middle {
            #expect(abs(at.midY - opened.clip.bounds.midY) < 2)
        } else {
            // Near the end: as far as the text goes.
            #expect(opened.clip.bounds.contains(NSPoint(x: 1, y: at.midY)))
            #expect(abs(opened.clip.bounds.maxY - opened.text.bounds.maxY) < 8)
        }
    }

    /// Lines shown again above keep the line at the top where it was, also far down the text.
    @Test func unfoldingFarAboveKeepsTheTopLine() async throws {
        let shown = Shown()
        shown.folds = LineFolds(changes: LineChanges(added: IndexSet(integersIn: 80..<200)), lineCount: 200)
        let opened = try await open(shown)
        defer { opened.window.close() }
        opened.clip.scroll(to: NSPoint(x: 0, y: opened.line("line 120").minY))
        opened.scroll.reflectScrolledClipView(opened.clip)
        shown.folds = nil
        try await settle(opened)
        #expect(opened.text.string.hasPrefix("line 1\n"))
        #expect(abs(opened.line("line 120").minY - opened.clip.bounds.minY) < 2)
    }

    /// Marks are washed on the file's lines, also while some fold, and come back after a new text.
    @Test func marksFollowTheFilesLines() async throws {
        let shown = Shown()
        shown.marks = [TextMark(line: 100, range: 5..<8, current: true), TextMark(line: 20, range: 0..<4)]
        let opened = try await open(shown)
        defer { opened.window.close() }
        func washed() -> [String] {
            let string = opened.text.string as NSString
            var out: [String] = [], at = 0
            while at < string.length {
                var range = NSRange()
                let wash = opened.layout.temporaryAttribute(.backgroundColor, atCharacterIndex: at, longestEffectiveRange: &range,
                                                            in: NSRange(location: 0, length: string.length))
                if wash != nil { out.append(string.substring(with: range)) }
                at = max(NSMaxRange(range), at + 1)
            }
            return out
        }
        #expect(washed() == ["line", "100"])
        shown.folds = LineFolds(changes: LineChanges(added: [99]), lineCount: 200)
        try await settle(opened)
        #expect(washed() == ["100"], "line 20 is folded")
        shown.folds = nil
        shown.version = 2
        shown.text = "new\n" + shown.text
        try await settle(opened)
        #expect(washed() == ["line", "99\n"], "the same columns, on the lines now there")
        shown.marks = []
        try await settle(opened)
        #expect(washed().isEmpty)
    }

    /// The same file in a new version stays where it was scrolled to.
    @Test func aNewVersionKeepsThePlace() async throws {
        let shown = Shown()
        let opened = try await open(shown)
        defer { opened.window.close() }
        opened.clip.scroll(to: NSPoint(x: 0, y: 900))
        opened.scroll.reflectScrolledClipView(opened.clip)
        let at = opened.clip.bounds.minY
        shown.version = 2
        shown.text += "one more\n"
        try await settle(opened)
        #expect(opened.text.string.hasSuffix("one more\n"))
        #expect(abs(opened.clip.bounds.minY - at) < 1)
    }

    /// Attach as Context on a selection across a fold gives the file's lines and text, the folded ones too.
    @Test func attachingAcrossAFoldTakesItsLines() async throws {
        let shown = Shown()
        shown.folds = LineFolds(changes: LineChanges(added: [99, 150]), lineCount: 200)
        let opened = try await open(shown)
        defer { opened.window.close() }
        let string = opened.text.string as NSString
        let from = string.range(of: "line 102").location
        opened.text.setSelectedRange(NSRange(location: from, length: NSMaxRange(string.range(of: "line 149")) - from))
        let row = opened.line("line 102")
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: opened.text.convert(NSPoint(x: 30, y: row.minY + 5), to: nil),
                                                    modifierFlags: [], timestamp: 0, windowNumber: opened.window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(opened.text.menu(for: event))
        #expect(menu.items.first?.title == "Attach as Context")
        menu.performActionForItem(at: 0)
        #expect(shown.attached.first?.0 == 102...149)
        #expect(shown.attached.first?.1 == (102...149).map { "line \($0)" }.joined(separator: "\n"))
    }
}
