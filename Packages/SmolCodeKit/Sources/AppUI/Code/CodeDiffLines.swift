import AppKit
import Highlighting
import Layouts

/// How the text differs from what it's compared with (ADR 0145): washes behind the added lines, and the removed ones drawn in
/// the room between lines.
@MainActor
final class CodeDiffLines {
    private let room: CodeLineRoom
    private var diff: LineChanges?
    /// The text the diff was applied to (the coordinator's `generation`).
    private var generation: Int?
    /// The removed lines' text color (the code's) they were made in.
    private var color: NSColor?
    private var highlight: Task<Void, Never>?

    init(room: CodeLineRoom) { self.room = room }

    /// `path`: the file's, for the removed lines' language.
    func set(_ new: LineChanges?, generation: Int, path: String) {
        let color = CodeTextView.textColor(room.theme)
        guard new != diff || self.generation != generation || color != self.color, room.textView != nil else { return }
        diff = new
        self.generation = generation
        self.color = color
        var below: [Int: RemovedLines] = [:], above: RemovedLines?
        let lines = room.index.count
        for (fileBefore, gone) in new?.removed ?? [:] where !gone.isEmpty && lines > 0 {
            let before = room.text.shownLine(atOrAfter: fileBefore)
            if before <= 0 {
                above = RemovedLines(gone + (above?.lines ?? []), color: color)
            } else {
                let line = min(before, lines) - 1  // past the last line: under it
                below[line] = RemovedLines((below[line]?.lines ?? []) + gone, color: color)
            }
        }
        room.setRemoved(below: below, above: above)
        // Their syntax colours, each block on its own, off the main thread; they show plain until then.
        highlight?.cancel()
        let blocks = Array(below.values) + (above.map { [$0] } ?? [])
        guard !blocks.isEmpty, let language = CodeLanguage(path: path) else { return }
        let texts = blocks.map(\.text)
        highlight = Task { [weak self] in
            let spans = await Task.detached(priority: .utility) {
                texts.map { Highlighter.shared.spans(for: $0, language: language) }
            }.value
            guard !Task.isCancelled, let self else { return }
            for (block, spans) in zip(blocks, spans) { block.color(spans) }
            self.room.textView?.needsDisplay = true
        }
    }

    /// Washes the added lines and draws the removed ones (before the text is drawn).
    func draw(_ lines: ClosedRange<Int>, in rect: NSRect) {
        guard let diff, !diff.isEmpty, let textView = room.textView else { return }
        addedWash.setFill()
        for line in lines where diff.added.contains(room.text.fileLine(line)) {
            room.lineRect(line)?.intersection(rect).fill(using: .sourceOver)
        }
        let x = textView.textContainerOrigin.x
        for (block, frame) in room.removedRects(lines) where frame.intersects(rect) {
            removedWash.setFill()
            frame.intersection(rect).fill(using: .sourceOver)
            block.draw(at: NSPoint(x: x, y: frame.minY), width: room.textWidth, in: rect)
        }
    }

    /// The same washes across the gutter (`fill`, for a rect of the text view).
    func drawGutter(_ lines: ClosedRange<Int>, fill: (NSRect, NSColor) -> Void) {
        guard let diff, !diff.isEmpty else { return }
        for line in lines where diff.added.contains(room.text.fileLine(line)) {
            if let rect = room.lineRect(line) { fill(rect, addedWash) }
        }
        for (_, frame) in room.removedRects(lines) { fill(frame, removedWash) }
    }

    private var addedWash: NSColor { NSColor(hex: room.theme.palette.added).withAlphaComponent(0.14) }  // raw: the diff's line wash
    private var removedWash: NSColor { NSColor(hex: room.theme.palette.removed).withAlphaComponent(0.14) }  // raw: the diff's line wash
}
