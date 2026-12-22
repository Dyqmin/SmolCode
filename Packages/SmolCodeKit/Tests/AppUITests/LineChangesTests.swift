import AppKit
import Git
import Layouts
import AppCore
@testable import ReadModel
import SwiftUI
import Testing
@testable import AppUI

/// The Files panel's diffs (ADR 0145): git's hunks and the Session's edits as lines of the file now, and how the code
/// view shows them.
struct LineChangesTests {
    private func edit(_ old: String, _ new: String, all: Bool = false, id: String = "t") -> FileEdit {
        let input: JSONValue = ["file_path": "/p/a.js", "old_string": .string(old), "new_string": .string(new), "replace_all": .bool(all)]
        return FileChanges.edits(name: "Edit", id: id, input: input, offset: 0, failed: false)[0].1
    }

    @Test func hunksBecomeLines() {
        // Line 2 changed into two, line 5 removed, a line added first.
        let changes = LineChanges(hunks: [
            DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, removed: []),
            DiffHunk(oldStart: 2, oldCount: 1, newStart: 3, newCount: 2, removed: ["two"]),
            DiffHunk(oldStart: 5, oldCount: 1, newStart: 6, newCount: 0, removed: ["five"]),
        ])
        #expect(Array(changes.added) == [0, 2, 3])
        #expect(changes.removed == [2: ["two"], 6: ["five"]])
        #expect(changes.starts == [0, 2, 6])
        #expect(changes.addedCount == 3 && changes.removedCount == 2)
        // Removed before the first line.
        #expect(LineChanges(hunks: [DiffHunk(oldStart: 1, oldCount: 2, newStart: 0, newCount: 0, removed: ["a", "b"])]).removed == [0: ["a", "b"]])
    }

    @Test func anEditIsFoundWhereItsNewTextIsNow() {
        let change = FileChange(path: "/p/a.js", edits: [edit("x\nold\ny", "x\nnew1\nnew2\ny"), edit("gone", "not here", id: "u")])
        let changes = LineChanges(session: change, text: "a\nb\nx\nnew1\nnew2\ny\nz\n")
        #expect(Array(changes.added) == [3, 4])
        #expect(changes.removed == [3: ["old"]])
        #expect(changes.unplaced == 1)
    }

    @Test func aChangedWordShowsItsWholeLines() {
        let change = FileChange(path: "/p/a.js", edits: [edit("alpha", "beta")])
        let changes = LineChanges(session: change, text: "let a = 1\nx = beta + 1\nend")
        #expect(Array(changes.added) == [1])
        #expect(changes.removed == [1: ["x = alpha + 1"]])
    }

    @Test func editsInACRLFFile() {
        let change = FileChange(path: "/p/a.js", edits: [edit("a\nold\n", "a\nnew\n"), edit("x", "y")])
        let changes = LineChanges(session: change, text: "top\r\na\r\nnew\r\nend y\r\n")
        #expect(Array(changes.added) == [2, 3])
        #expect(changes.removed == [2: ["old"], 3: ["end x"]])
    }

    @Test func replaceAllAndWrites() {
        let all = FileChange(path: "/p/a.js", edits: [edit("a()", "b()", all: true)])
        let changes = LineChanges(session: all, text: "b()\nc\nb()\n")
        #expect(Array(changes.added) == [0, 2])
        #expect(changes.removed == [0: ["a()"], 2: ["a()"]])

        let input: JSONValue = ["file_path": "/p/a.js", "content": "1\n2\n"]
        let write = FileChanges.edits(name: "Write", id: "w", input: input, offset: 0, failed: false)[0].1
        #expect(Array(LineChanges(session: FileChange(path: "/p/a.js", edits: [write]), text: "1\n2\n3").added) == [0, 1, 2])
        #expect(LineChanges.lineCount(of: "1\n2\n") == 2 && LineChanges.lineCount(of: "1\n2") == 2 && LineChanges.lineCount(of: "") == 0)
    }

    /// The code view makes room for removed lines (above the first line, between lines and after the last one
    /// without a line break) and washes added lines green and removed ones red, in the gutter too.
    @MainActor @Test func theCodeViewShowsTheDiff() async throws {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let diff = LineChanges(added: [1, 2], removed: [0: ["gone first"], 5: ["gone a", "gone b"], 20: ["gone last"]])

        func render(_ diff: LineChanges?) async throws -> (height: CGFloat, green: Int, red: Int, gutterGreen: Int, image: NSBitmapImageRep) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: CodeTextView(id: "a.ts", version: 1, text: text, spans: nil, diff: diff)
                .frame(width: 500, height: 600)
                .environment(\.theme, Theme.default.resolved(tone: .light)))  // the window's tone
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
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)
            let rect = scroll.bounds
            let bitmap = try #require(scroll.bitmapImageRepForCachingDisplay(in: rect))
            scroll.cacheDisplay(in: rect, to: bitmap)
            let gutter = Int((scroll.verticalRulerView?.ruleThickness ?? 0) * bitmap.size.width == 0 ? 0
                             : (scroll.verticalRulerView?.ruleThickness ?? 0) * CGFloat(bitmap.pixelsWide) / rect.width)
            var (green, red, gutterGreen) = (0, 0, 0)
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if c.greenComponent - c.redComponent > 0.02 { green += 1; if x < gutter { gutterGreen += 1 } }
                    if c.redComponent - c.greenComponent > 0.02 { red += 1 }
                }
            }
            let height = textView.layoutManager!.usedRect(for: textView.textContainer!).height
            return (height, green, red, gutterGreen, bitmap)
        }
        let plain = try await render(nil)
        let shown = try await render(diff)
        if let folder = ProcessInfo.processInfo.environment["LINE_CHANGES_PNG"] {
            try shown.image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "diff.png"))
        }
        let line = CodeTextView.font.ascender - CodeTextView.font.descender
        #expect(shown.height - plain.height >= 4 * line)  // four removed lines
        #expect(plain.green == 0 && plain.red == 0)
        #expect(shown.green - plain.green > 100 && shown.red - plain.red > 100 && shown.gutterGreen - plain.gutterGreen > 10)
    }
}
