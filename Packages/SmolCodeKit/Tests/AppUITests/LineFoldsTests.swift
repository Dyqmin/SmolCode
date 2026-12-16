import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// A diff tab's unchanged lines folded (ADR 0145): which lines show, the shown text's way to the file's lines and
/// offsets, and the code view drawing the folds as bars that show their lines when clicked.
struct LineFoldsTests {
    @Test func changesShowWithTheirContext() {
        // Line 50 changed, lines before 80 removed, in a 100-line file.
        let folds = LineFolds(changes: LineChanges(added: [50], removed: [80: ["x"]]), lineCount: 100)
        #expect(folds.shown == [47..<54, 77..<83])
        #expect(folds.folds == [0..<47, 54..<77, 83..<100])
        // A gap too short to fold shows; so do the lines asked for.
        let near = LineFolds(changes: LineChanges(added: [10, 19]), lineCount: 30, keep: [0])
        #expect(near.shown == [0..<1, 7..<23])
        #expect(LineFolds(changes: LineChanges(added: [2]), lineCount: 8).shown == [0..<8])
        // Removed lines at the end: the last lines show.
        #expect(LineFolds(changes: LineChanges(removed: [100: ["x"]]), lineCount: 100).shown == [97..<100])
    }

    @Test func aFoldsArrows() {
        #expect(LineFolds.arrows(0..<10, lineCount: 100) == [.all])
        #expect(LineFolds.arrows(0..<40, lineCount: 100) == [.up])
        #expect(LineFolds.arrows(50..<100, lineCount: 100) == [.down])
        #expect(LineFolds.arrows(10..<60, lineCount: 100) == [.down, .up])
        #expect(LineFolds.Arrow.down.lines(of: 10..<60) == 10..<30)
        #expect(LineFolds.Arrow.up.lines(of: 10..<60) == 40..<60)
        #expect(LineFolds.Arrow.all.lines(of: 10..<60) == 10..<60)
    }

    @Test func theShownTextMapsToTheFile() {
        let text = (0..<20).map { "l\($0)" }.joined(separator: "\r\n") + "\r\n"
        let starts = FoldedText.lineStarts(text)
        #expect(starts.count == 20)
        let folds = LineFolds(changes: LineChanges(added: [8]), lineCount: 20)
        #expect(folds.shown == [5..<12])
        let folded = FoldedText(text as NSString, starts: starts, folds: folds)
        // The last shown line loses its line break: lines fold after it.
        #expect(folded.text == "l5\r\nl6\r\nl7\r\nl8\r\nl9\r\nl10\r\nl11")
        #expect(folded.folds.map(\.lines) == [0..<5, 12..<20])
        #expect(folded.folds.map(\.under) == [nil, 6])
        #expect(folded.fileLine(0) == 5 && folded.fileLine(6) == 11)
        #expect(folded.shownLine(8) == 3 && folded.shownLine(2) == nil && folded.shownLine(15) == nil)
        #expect(folded.shownLine(atOrAfter: 2) == 0 && folded.shownLine(atOrAfter: 15) == 7)
        let l8 = (text as NSString).range(of: "l8").location
        #expect(folded.fileOffset(12) == l8)

        // Two segments: a range across the fold is the file's text, folded lines too.
        let two = FoldedText(text as NSString, starts: starts, folds: LineFolds(changes: LineChanges(added: [3, 15]), lineCount: 20))
        #expect(two.segments.map(\.lines) == [0..<7, 12..<20])  // one line after: too short to fold
        let shown = two.text as NSString
        let range = NSRange(location: shown.range(of: "l6").location, length: shown.range(of: "l12").location + 3 - shown.range(of: "l6").location)
        let file = (text as NSString).substring(with: two.fileRange(range))
        #expect(file == (6...12).map { "l\($0)" }.joined(separator: "\r\n"))
        // A range ending at a fold stays before it.
        let end = shown.range(of: "l12").location
        #expect(two.fileOffset(end, ending: true) == (text as NSString).range(of: "l7").location)
        #expect(two.fileOffset(end) == (text as NSString).range(of: "l12").location)

        // A blank last shown line keeps its line break: it's a line of its own, with the fold's bar under it.
        let blank = "a\nb\nc\n\nd\ne\nf\ng\nh\n"
        let foldsBlank = FoldedText(blank as NSString, starts: FoldedText.lineStarts(blank),
                                    folds: LineFolds(changes: LineChanges(added: [0]), lineCount: 9))
        #expect(foldsBlank.text == "a\nb\nc\n\n")
        #expect(foldsBlank.folds.map(\.lines) == [4..<9] && foldsBlank.folds.map(\.under) == [3])

        // Folds worked out for a longer, older text fit a shorter new one: nothing past its end is cut or folded.
        let short = "l0\nl1\nl2\nl3\nl4\nl5\nl6"
        let stale = FoldedText(short as NSString, starts: FoldedText.lineStarts(short), folds: folds)
        #expect(stale.text == "l5\nl6" && stale.folds.map(\.lines) == [0..<5] && stale.lineCount == 7)
    }

    /// The code view shows only the shown lines, with a bar for each fold numbered as the file's, and a click on a
    /// bar asks for its lines.
    @MainActor @Test func theCodeViewFoldsAndUnfolds() async throws {
        let text = (1...200).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let diff = LineChanges(added: [99], removed: [150: ["gone"]])
        let folds = LineFolds(changes: diff, lineCount: 200)
        var asked: [Range<Int>] = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        func view(_ folds: LineFolds) -> some View {
            CodeTextView(id: "a.ts", version: 1, text: text, spans: nil, diff: diff, folds: folds, onExpand: { asked.append($0) })
                .frame(width: 500, height: 600)
        }
        let hosting = NSHostingView(rootView: view(folds))
        window.contentView = hosting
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
        let textView = try #require(scroll.documentView as? CodeNSTextView)
        // With a mouse attached, macOS switches the process to legacy scrollers about half a second after its first
        // scroll view, and the scroll view tiles for it later. Narrowed by the scroller then, the text view scrolls its
        // selection back into view (NSTextView), which moved the lines checked below. Tile now, and from here on the
        // test doesn't wait, so the switch can't land in the middle of it.
        scroll.tile()
        #expect(textView.string.hasPrefix("line 97\nline 98\nline 99\nline 100\n"))
        #expect(textView.string.hasSuffix("line 153"))
        #expect(textView.string.components(separatedBy: "\n").count == 7 + 6)
        if let folder = ProcessInfo.processInfo.environment["LINE_CHANGES_PNG"] {
            let bitmap = try #require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
            scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "folds.png"))
        }
        // The bar above the first line: clicking it asks for the lines before.
        let top = textView.textContainerOrigin.y + 4
        #expect(textView.clickExtras?(NSPoint(x: 100, y: top)) == true)
        #expect(asked == [0..<96])
        // A click on the text isn't a fold's.
        let layout = try #require(textView.layoutManager)
        let first = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: 0), effectiveRange: nil)
        #expect(textView.clickExtras?(NSPoint(x: 100, y: first.maxY + textView.textContainerOrigin.y - 4)) == false)
        // Copying across the fold between the changes copies its lines too.
        let shown = textView.string as NSString
        let from = shown.range(of: "line 102").location
        textView.setSelectedRange(NSRange(location: from, length: shown.range(of: "line 148").location - from + 8))
        let board = NSPasteboard(name: .init("LineFoldsTests"))
        #expect(textView.writeSelection(to: board, types: [.string]))
        #expect(board.string(forType: .string) == (102...148).map { "line \($0)" }.joined(separator: "\n"))

        // Showing the fold between the changes keeps the line above its bar where it was.
        func lineTop(_ line: String) -> CGFloat {
            let at = (textView.string as NSString).range(of: line).location
            return layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: at), effectiveRange: nil).minY
                - scroll.contentView.bounds.minY
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
        scroll.reflectScrolledClipView(scroll.contentView)
        let before = lineTop("line 103")
        let above = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: shown.range(of: "line 103").location),
                                                effectiveRange: nil)
        asked = []
        #expect(textView.clickExtras?(NSPoint(x: 100, y: above.maxY + textView.textContainerOrigin.y - 4)) == true)
        #expect(asked == [103..<147])
        hosting.rootView = view(LineFolds(changes: diff, lineCount: 200, keep: IndexSet(integersIn: 103..<147)))
        window.layoutIfNeeded()
        #expect(textView.string.contains("line 120\nline 121"))
        #expect(abs(lineTop("line 103") - before) < 1)
    }
}
