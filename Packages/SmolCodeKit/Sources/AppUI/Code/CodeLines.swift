import Foundation

/// Where a text's lines are (0-based, by UTF-16 offsets). Everything in the code view that speaks of lines goes by it.
struct CodeLines {
    /// Where each line starts, the empty one after a last line break too.
    let starts: [Int]
    let length: Int
    /// The longest line's length, without its line break (as `Highlighter.maxLineLength` counts).
    let longest: Int

    init(_ text: String = "") {
        var starts = [0]
        var offset = 0, longest = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                longest = max(longest, offset - 1 - starts[starts.count - 1])
                starts.append(offset)
            }
        }
        self.starts = starts
        length = offset
        self.longest = max(longest, offset - starts[starts.count - 1])
    }

    /// Lines with text: not the empty one after a last line break.
    var count: Int { starts.count - (starts.count > 1 && starts.last == length ? 1 : 0) }

    /// Line `line`'s characters, its line break included; nil past the end.
    func range(of line: Int) -> NSRange? {
        guard line >= 0, line < starts.count else { return nil }
        let end = line + 1 < starts.count ? starts[line + 1] : length
        return NSRange(location: starts[line], length: end - starts[line])
    }

    func line(at offset: Int) -> Int {
        var (low, high) = (0, starts.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The lines a range touches; a range ending just after a line break stops at that line.
    func lines(of range: NSRange) -> ClosedRange<Int> {
        let first = line(at: range.location)
        return first...max(first, range.length > 0 ? line(at: NSMaxRange(range) - 1) : first)
    }
}

/// A file's text as the code view shows it, whole or with lines folded away (ADR 0145), and the way between the shown lines
/// and the file's (both 0-based).
struct CodeShownText {
    /// The file's whole text.
    private(set) var file = ""
    private(set) var folds: LineFolds?
    /// Nil while all lines show.
    private(set) var folded: FoldedText?
    /// The file's length (UTF-16) and where its lines start, worked out once it folds.
    private(set) var fileLength = 0
    private var fileStarts: [Int]?

    var shown: String { folded?.text ?? file }

    /// A new text for the file, or nil when only the folds are others.
    mutating func show(_ text: String?, folds: LineFolds?) {
        if let text {
            file = text
            fileStarts = nil
        }
        self.folds = folds
        guard let folds else { folded = nil; return }
        let starts = fileStarts ?? FoldedText.lineStarts(file)
        if fileStarts == nil {
            fileStarts = starts
            fileLength = file.utf16.count
        }
        folded = FoldedText(file as NSString, starts: starts, folds: folds)
    }

    /// The file's line shown as line `line`.
    func fileLine(_ line: Int) -> Int { folded?.fileLine(line) ?? line }

    /// The line showing the file's line `line`; nil when it's folded.
    func shownLine(_ line: Int) -> Int? { folded.map { $0.shownLine(line) } ?? line }

    /// The line showing the file's line `line`, or the next one that shows.
    func shownLine(atOrAfter line: Int) -> Int { folded?.shownLine(atOrAfter: line) ?? line }

    /// The file's text under a range of the shown text (across a fold, the folded lines too); nil while all show.
    func fileText(for range: NSRange) -> String? {
        folded.map { (file as NSString).substring(with: $0.fileRange(range)) }
    }
}
