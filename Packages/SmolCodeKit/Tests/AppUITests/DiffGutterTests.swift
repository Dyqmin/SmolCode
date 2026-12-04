import Testing
@testable import AppUI
@testable import ReadModel

@MainActor
struct DiffGutterTests {
    private func edit(_ id: String, start: Int?, lines: [(DiffLine.Kind, Int?, Int?)]) -> FileEdit {
        FileEdit(kind: .edit, offset: 0, toolUseID: id, replaceAll: false, failed: false,
                 lines: lines.enumerated().map { i, l in
                     var line = DiffLine(kind: l.0, text: "x", index: i)
                     line.oldNumber = l.1
                     line.newNumber = l.2
                     return line
                 }, startLine: start)
    }

    private func rows(_ edits: [FileEdit]) -> [DiffRow] {
        edits.flatMap { e in e.lines.indices.map { DiffRow(id: "\(e.id)/\($0)", kind: .line(path: "a.ts", edit: e, index: $0)) } }
    }

    /// A new file has no old numbers: only the new column, as wide as its largest number.
    @Test func aNewFileHasOnlyTheNewColumn() {
        let written = edit("w", start: 1, lines: (1...33).map { (.added, nil, $0) })
        let gutter = DiffGutter(rows: rows([written]))
        #expect(gutter.oldDigits == 0 && gutter.newDigits == 2)
        #expect(abs(gutter.width - (2 * DiffLineCell.charWidth + DiffGutter.spacing)) < 0.001)
    }

    @Test func bothColumnsSizeToTheirLargestNumber() {
        let change = edit("e", start: 98, lines: [(.context, 98, 98), (.removed, 99, nil), (.added, nil, 99), (.added, nil, 100)])
        let gutter = DiffGutter(rows: rows([change]))
        #expect(gutter.oldDigits == 2 && gutter.newDigits == 3)
    }

    /// Edits whose place in the file isn't known add no numbers.
    @Test func unnumberedEditsHaveNoColumns() {
        let lost = edit("l", start: nil, lines: [(.added, nil, nil)])
        #expect(DiffGutter(rows: rows([lost])) == .none)
        #expect(DiffGutter.none.width == 0)
    }
}
