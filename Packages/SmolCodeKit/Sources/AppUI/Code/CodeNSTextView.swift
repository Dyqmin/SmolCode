import AppKit

/// The code view's text view: it lets its coordinator draw the diff's washes, removed lines and fold bars under the
/// text, take clicks on the bars, and copy the file's text across a fold.
final class CodeNSTextView: NSTextView {
    /// AppKit keeps the first visible line at the top edge when a new width wraps the text again. At the top of the file that
    /// scrolled the space above line 1 away, so there it stays at the top.
    override func setFrameSize(_ newSize: NSSize) {
        guard let clip = superview as? NSClipView else { return super.setFrameSize(newSize) }
        let top = -clip.contentInsets.top
        let atTop = clip.bounds.minY <= top
        super.setFrameSize(newSize)
        guard atTop, clip.bounds.minY > top else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    var drawExtras: ((NSRect) -> Void)?
    /// Handles a click at a point (a fold's bar): true when it did.
    var clickExtras: ((NSPoint) -> Bool)?
    /// The file's text under a range of the shown text, when it isn't the same.
    var copiedText: ((NSRange) -> String?)?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawExtras?(rect)
    }

    override func mouseDown(with event: NSEvent) {
        if clickExtras?(convert(event.locationInWindow, from: nil)) == true { return }
        super.mouseDown(with: event)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let ranges = selectedRanges.map(\.rangeValue)
        guard ranges.count == 1, types.contains(.string), let text = copiedText?(ranges[0]) else {
            return super.writeSelection(to: pboard, types: types)
        }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }
}

/// The code view's layout manager: the selection's fill leaves out the removed lines drawn in the room between lines
/// (the room is part of a line's fragment, which a selection across it fills).
final class CodeLayoutManager: NSLayoutManager {
    var excluded: (@MainActor (NSRect) -> [NSRect])?

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        let rects = UnsafeBufferPointer(start: rectArray, count: rectCount)
        let bounds = rects.reduce(NSRect.null) { $0.union($1) }
        let excluded = self.excluded  // drawing runs on the main thread
        let holes = excluded.map { find in MainActor.assumeIsolated { find(bounds) } } ?? []
        guard !holes.isEmpty else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(rect: bounds)
        for hole in holes { clip.append(NSBezierPath(rect: hole)) }
        clip.windingRule = .evenOdd
        clip.addClip()
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        NSGraphicsContext.restoreGraphicsState()
    }
}
