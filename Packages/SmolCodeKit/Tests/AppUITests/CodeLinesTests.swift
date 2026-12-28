import Foundation
import Testing
@testable import AppUI

/// The code view's lines, without a view.
struct CodeLinesTests {
    @Test func linesAreFoundByTheirOffsets() {
        let lines = CodeLines("ab\n\ncdé\n")
        #expect(lines.starts == [0, 3, 4, 8] && lines.length == 8 && lines.longest == 3)
        #expect(lines.count == 3, "the empty one after the last line break isn't a line")
        #expect((0..<9).map(lines.line(at:)) == [0, 0, 0, 1, 2, 2, 2, 2, 3])
        #expect(lines.range(of: 0) == NSRange(location: 0, length: 3))
        #expect(lines.range(of: 3) == NSRange(location: 8, length: 0))
        #expect(lines.range(of: 4) == nil && lines.range(of: -1) == nil)
        #expect(lines.lines(of: NSRange(location: 1, length: 3)) == 0...1, "ends just after a line break")
        #expect(lines.lines(of: NSRange(location: 1, length: 4)) == 0...2)
        #expect(lines.lines(of: NSRange(location: 4, length: 0)) == 2...2)
        #expect(CodeLines("").count == 1 && CodeLines("a").count == 1)
    }

    @Test func foldedLinesMapToTheFiles() {
        let file = (0..<40).map { "l\($0)" }.joined(separator: "\n")
        var text = CodeShownText()
        text.show(file, folds: nil)
        #expect(text.shown == file && text.fileLine(7) == 7 && text.shownLine(7) == 7)
        #expect(text.fileText(for: NSRange(location: 0, length: 2)) == nil)

        // Lines 7–13 and 27–33 show. The file's text isn't given again when only the folds change.
        text.show(nil, folds: LineFolds(changes: LineChanges(added: [10, 30]), lineCount: 40))
        #expect(text.shown.hasPrefix("l7\nl8") && text.fileLength == file.utf16.count)
        #expect(text.fileLine(0) == 7 && text.fileLine(7) == 27)
        #expect(text.shownLine(27) == 7 && text.shownLine(20) == nil && text.shownLine(atOrAfter: 20) == 7)
        let across = (text.shown as NSString).range(of: "l13\nl27")
        #expect(text.fileText(for: across) == (13...27).map { "l\($0)" }.joined(separator: "\n"))

        text.show("other", folds: nil)
        #expect(text.shown == "other" && text.folded == nil)
    }
}
