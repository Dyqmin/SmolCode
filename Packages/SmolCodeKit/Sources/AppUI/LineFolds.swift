import Foundation

/// Which lines of a diff tab's file show while its unchanged lines are folded (ADR 0145), as GitHub shows a diff:
/// each change with `context` lines either side, and the lines asked for (code comments' lines, lines shown from a
/// fold). The rest fold into bars, which show their lines when clicked.
struct LineFolds: Equatable, Sendable {
    /// The lines shown (0-based), in order, with a fold between each two (and before the first, after the last when
    /// they don't reach the file's ends).
    let shown: [Range<Int>]
    /// The file's lines.
    let lineCount: Int

    /// Lines shown either side of a change (git's default context).
    static let context = 3
    /// The fewest lines that fold: fewer show, as a fold's bar is about a line high itself.
    static let shortest = 4
    /// Lines a fold's arrows show at a time (GitHub's).
    static let step = 20

    init(changes: LineChanges, lineCount: Int, keep: IndexSet = IndexSet()) {
        var lines = IndexSet()
        func add(_ lower: Int, _ upper: Int) {
            let range = max(0, lower)..<min(lineCount, upper)
            if !range.isEmpty { lines.insert(integersIn: range) }
        }
        for run in changes.added.rangeView { add(run.lowerBound - Self.context, run.upperBound + Self.context) }
        // Removed lines sit before their line: the lines either side of where they were.
        for line in changes.removed.keys { add(line - Self.context, line + Self.context) }
        for run in keep.rangeView { add(run.lowerBound, run.upperBound) }
        var shown: [Range<Int>] = []
        for run in lines.rangeView {
            let end = shown.last?.upperBound ?? 0
            if run.lowerBound - end >= Self.shortest {
                shown.append(run)
            } else if let last = shown.popLast() {
                shown.append(last.lowerBound..<run.upperBound)
            } else {
                shown.append(0..<run.upperBound)
            }
        }
        if let last = shown.last, lineCount - last.upperBound < Self.shortest {
            shown[shown.count - 1] = last.lowerBound..<lineCount
        }
        self.shown = shown
        self.lineCount = lineCount
    }

    /// The folded lines: before the first shown, between, and after the last.
    var folds: [Range<Int>] {
        var folds: [Range<Int>] = []
        var end = 0
        for range in shown {
            if range.lowerBound > end { folds.append(end..<range.lowerBound) }
            end = range.upperBound
        }
        if lineCount > end { folds.append(end..<lineCount) }
        return folds
    }

    /// What a fold's bar offers: its arrows, each showing up to `step` lines under the lines before it (down) or over
    /// the lines after it (up); a fold of `step` lines or fewer has one arrow for all of it. Clicking the bar itself
    /// shows all of it.
    static func arrows(_ fold: Range<Int>, lineCount: Int) -> [Arrow] {
        guard fold.count > step else { return [.all] }
        var arrows: [Arrow] = []
        if fold.lowerBound > 0 { arrows.append(.down) }
        if fold.upperBound < lineCount { arrows.append(.up) }
        return arrows
    }

    enum Arrow: Equatable, Sendable {
        case down, up, all

        /// The lines of `fold` it shows.
        func lines(of fold: Range<Int>) -> Range<Int> {
            switch self {
            case .all: fold
            case .down: fold.lowerBound..<min(fold.upperBound, fold.lowerBound + LineFolds.step)
            case .up: max(fold.lowerBound, fold.upperBound - LineFolds.step)..<fold.upperBound
            }
        }

        var symbol: String {
            switch self {
            case .all: "arrow.up.and.down"
            case .down: "arrow.down"
            case .up: "arrow.up"
            }
        }

        func help(_ fold: Range<Int>) -> String {
            switch self {
            case .all: "Show \(fold.count == 1 ? "this line" : "these \(fold.count) lines")"
            case .down: "Show \(LineFolds.step) more lines below"
            case .up: "Show \(LineFolds.step) more lines above"
            }
        }
    }
}

/// A file's text with its folded lines left out, as the code view shows it, and the way between its lines and
/// offsets and the file's (ADR 0145). The shown text is the shown lines one after another, so a long file with a few
/// changes is a short text; the last shown line loses its line break when lines fold after it.
struct FoldedText {
    struct Segment {
        /// The file's lines it holds, and the shown text's line it starts at.
        let lines: Range<Int>
        let line: Int
        /// Where it starts in the file's text and in the shown text (UTF-16), and its length.
        let offset: Int
        let shownOffset: Int
        let length: Int
    }

    let text: String
    let segments: [Segment]
    /// The folds, each with the shown line it's under (nil: above the first).
    let folds: [(lines: Range<Int>, under: Int?)]
    /// The text's lines.
    let lineCount: Int

    /// `starts`: where each of the file's lines starts (UTF-16), as `FoldedText.lineStarts` finds them.
    init(_ file: NSString, starts: [Int], folds: LineFolds) {
        let length = file.length
        // The text's own lines: folds worked out for an older text (it's being read again) still fit it.
        let count = starts.count
        let shownText = NSMutableString()
        var segments: [Segment] = []
        var line = 0
        let ranges = folds.shown.compactMap { range in range.lowerBound < count ? range.lowerBound..<min(range.upperBound, count) : nil }
        for (i, range) in ranges.enumerated() {
            let start = starts[range.lowerBound]
            var end = range.upperBound < count ? starts[range.upperBound] : length
            if i == ranges.count - 1, range.upperBound < count {
                // Lines fold after it: no line break, or the shown text would end in an empty line. A blank line keeps
                // its own: it would be that empty line, which has no fragment to put the fold's bar under.
                var cut = end - 1
                if cut > start, file.character(at: cut - 1) == 0x0D { cut -= 1 }
                if cut > starts[range.upperBound - 1] { end = cut }
            }
            segments.append(Segment(lines: range, line: line, offset: start, shownOffset: shownText.length, length: end - start))
            shownText.append(file.substring(with: NSRange(location: start, length: end - start)))
            line += range.count
        }
        text = shownText as String
        self.segments = segments
        lineCount = count
        // The folds: before, between and after the segments, each under the last line before it.
        var folds: [(lines: Range<Int>, under: Int?)] = []
        var next = 0
        for segment in segments {
            if segment.lines.lowerBound > next { folds.append((next..<segment.lines.lowerBound, segment.line == 0 ? nil : segment.line - 1)) }
            next = segment.lines.upperBound
        }
        if count > next, !segments.isEmpty { folds.append((next..<count, line - 1)) }
        self.folds = folds
    }

    /// Where each line of `text` starts (UTF-16): a line after the last line break only when text follows it.
    static func lineStarts(_ text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        if starts.count > 1, starts.last == offset { starts.removeLast() }
        return starts
    }

    /// The segment holding shown line `line` (the last for a line past the end).
    private func segment(line: Int) -> Segment {
        var (low, high) = (0, segments.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if segments[mid].line <= line { low = mid } else { high = mid - 1 }
        }
        return segments[low]
    }

    /// The file's line (0-based) for shown line `line`.
    func fileLine(_ line: Int) -> Int {
        guard !segments.isEmpty else { return line }
        let segment = segment(line: line)
        return segment.lines.lowerBound + line - segment.line
    }

    /// The first segment ending after the file's line `line`, if any.
    private func segment(fileLine line: Int) -> Segment? {
        var (low, high) = (0, segments.count)
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].lines.upperBound > line { high = mid } else { low = mid + 1 }
        }
        return low < segments.count ? segments[low] : nil
    }

    /// The shown line for the file's line `line`, or the first shown after it when it's folded (the shown text's
    /// line count past the last).
    func shownLine(atOrAfter line: Int) -> Int {
        guard let segment = segment(fileLine: line) else { return segments.last.map { $0.line + $0.lines.count } ?? 0 }
        return segment.line + max(0, line - segment.lines.lowerBound)
    }

    /// The shown line for the file's line `line`; nil when it's folded.
    func shownLine(_ line: Int) -> Int? {
        guard let segment = segment(fileLine: line), segment.lines.contains(line) else { return nil }
        return segment.line + line - segment.lines.lowerBound
    }

    /// The segment holding shown offset `offset`; with `ending`, one that ends there wins over one that starts there.
    func segment(offset: Int, ending: Bool = false) -> Segment? {
        guard !segments.isEmpty else { return nil }
        var (low, high) = (0, segments.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if segments[mid].shownOffset <= offset { low = mid } else { high = mid - 1 }
        }
        if ending, low > 0, segments[low].shownOffset == offset { return segments[low - 1] }
        return segments[low]
    }

    /// The file's offset for shown offset `offset`. A range's end (`ending`) at a fold stays before the fold.
    func fileOffset(_ offset: Int, ending: Bool = false) -> Int {
        guard let segment = segment(offset: offset, ending: ending) else { return offset }
        return segment.offset + min(offset - segment.shownOffset, segment.length)
    }

    /// The file's text for a range of the shown text: across a fold, the folded lines too.
    func fileRange(_ range: NSRange) -> NSRange {
        let start = fileOffset(range.location)
        let end = fileOffset(NSMaxRange(range), ending: true)
        return NSRange(location: start, length: max(0, end - start))
    }
}
