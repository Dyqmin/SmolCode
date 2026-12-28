import AppKit
import Highlighting
import Layouts

/// A text's syntax colours, looked up by offset while drawing (`CodeTextView`): the spans stay packed, with a
/// checkpoint every 64 spans, and drawing's in-order lookups continue from the last one.
@MainActor final class SpanColors {
    private let spans: PackedSpans
    private let checkpoints: [PackedSpans.Checkpoint]
    private var roles: [UInt8: NSColor?] = [:]
    /// Where the last lookup's run started reading: the iterator before its span, and the previous span's end.
    private var cursor: (iterator: PackedSpans.Iterator, previousEnd: Int)?

    init(_ spans: PackedSpans) {
        self.spans = spans
        checkpoints = spans.checkpoints(every: 64)
    }

    /// The colour at `offset` and the range it holds over: a span's, or (nil, the text's own colour) the gap
    /// before the next span.
    func run(at offset: Int, length: Int) -> (color: NSColor?, range: NSRange) {
        var iterator: PackedSpans.Iterator
        var previousEnd: Int
        if let cursor, offset >= cursor.previousEnd {
            (iterator, previousEnd) = cursor
        } else {
            // The last checkpoint whose span starts at or before `offset`.
            var (low, high) = (0, checkpoints.count)
            while low < high {
                let mid = (low + high) / 2
                if Int(checkpoints[mid].location) <= offset { low = mid + 1 } else { high = mid }
            }
            if low == 0 {
                (iterator, previousEnd) = (spans.makeIterator(), 0)
            } else {
                (iterator, previousEnd) = (spans.makeIterator(from: checkpoints[low - 1]), Int(checkpoints[low - 1].end))
            }
        }
        while true {
            let before = (iterator, previousEnd)
            guard let (location, spanLength, role) = iterator.nextRaw() else {
                cursor = before
                return (nil, NSRange(location: previousEnd, length: max(0, length - previousEnd)))
            }
            let start = Int(location), end = start + Int(spanLength)
            if offset < start {
                cursor = before
                return (nil, NSRange(location: previousEnd, length: start - previousEnd))
            }
            if offset < end {
                cursor = before
                return (color(role), NSRange(location: start, length: end - start))
            }
            previousEnd = end
        }
    }

    private func color(_ role: UInt8) -> NSColor? {
        if let color = roles[role] { return color }
        let color = SyntaxPalette.nsColor(for: PackedSpans.roleName(role), scope: .code)
        roles[role] = color
        return color
    }
}
