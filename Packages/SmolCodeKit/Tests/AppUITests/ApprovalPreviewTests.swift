import Testing
@testable import AppUI

/// An approval card never cuts what it asks about without saying so.
struct ApprovalPreviewTests {
    private func lines(_ n: Int) -> String { (1...n).map { "line \($0)" }.joined(separator: "\n") }

    @Test func shortTextIsShownWhole() {
        for text in ["", "hello", "hello\n", lines(12), lines(12) + "\n"] {
            #expect(!ApprovalPreview(text).isCut, "\(text.debugDescription)")
        }
    }

    @Test func manyLinesAreCutAndCounted() {
        let p = ApprovalPreview(lines(40))
        #expect(p.shown == lines(12) && p.full == lines(40))
        #expect(p.isCut && p.showAllTitle == "Show all 40 lines")
        #expect(ApprovalPreview(lines(13) + "\n").showAllTitle == "Show all 13 lines")
    }

    @Test func aLongLineIsCutByCharacters() {
        let p = ApprovalPreview(String(repeating: "a", count: 900))
        #expect(p.shown.count == 800 && p.isCut && p.showAllTitle == "Show all 900 characters")
    }

    @Test func anEditAlwaysShowsBothSides() {
        let p = ApprovalPreview.edit(old: lines(50), new: "short")
        #expect(p.isCut && p.shown.hasSuffix("line 6…\n+ short"))
        #expect(p.full.contains("− line 50\n+ short") && p.showAllTitle == "Show all 51 lines")
        #expect(!ApprovalPreview.edit(old: "a\nb", new: "c").isCut)
    }
}
