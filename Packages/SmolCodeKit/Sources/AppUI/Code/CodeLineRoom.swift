import AppKit
import Layouts

/// Where the shown text's lines are in the code view, and the room around them: under a line its cards, then the lines the
/// diff removed after it, then a fold's bar; above the first line a fold's bar, then the lines removed before it. The room is
/// part of the line's fragment, made as the text is laid out (no paragraph style in the text: it works on a last line
/// without a line break too). What's drawn there, and the cards, ask here where they go.
@MainActor
final class CodeLineRoom {
    weak var textView: NSTextView?
    weak var gutter: NSView?
    var theme = Theme.current
    /// The way between the shown lines and the file's.
    var text = CodeShownText()
    /// The shown text's lines.
    var index = CodeLines()

    /// The height of the cards under each line, with their gaps.
    private var cards: [Int: CGFloat] = [:]
    /// Removed lines by the line they're drawn under, and those removed before the first line.
    private(set) var removedBelow: [Int: RemovedLines] = [:]
    private(set) var removedAbove: RemovedLines?
    /// The folds' bars: under a shown line, and above the first.
    private(set) var foldBelow: [Int: Range<Int>] = [:]
    private(set) var foldAbove: Range<Int>?

    /// Room under a line for its cards and a fold's bar (`roomUnder` adds the removed lines).
    private var room: [Int: CGFloat] = [:]
    /// The lines with room under them by where each ends (UTF-16 offset after its line break), as the layout manager's
    /// delegate sees fragments.
    private var lineByEnd: [Int: Int] = [:]
    /// The fold's bar above the first line.
    private var topBar: CGFloat = 0
    /// Lines whose removed lines changed since their room was made.
    private var removedChanged: Set<Int> = []

    // MARK: What goes around the lines

    /// The text view has a new text (`text`, `index`): it's laid out afresh, with its folds' bars. Its room comes with the cards.
    func textReplaced() {
        foldAbove = nil
        foldBelow = [:]
        for fold in text.folded?.folds ?? [] {
            if let under = fold.under { foldBelow[under] = fold.lines } else { foldAbove = fold.lines }
        }
        room = [:]
        lineByEnd = [:]
        topBar = 0
        removedBelow = [:]
        removedAbove = nil
        removedChanged = []
    }

    /// Their room is made with the cards' (`setCards`), which come after the diff.
    func setRemoved(below: [Int: RemovedLines], above: RemovedLines?) {
        removedChanged.formUnion(removedBelow.keys)
        removedChanged.formUnion(below.keys)
        if removedAbove != nil || above != nil { removedChanged.insert(0) }
        removedBelow = below
        removedAbove = above
        redraw()
    }

    /// The heights of the cards under each line. Makes the room for everything around the lines.
    func setCards(_ heights: [Int: CGFloat]) {
        cards = heights
        var wanted = heights
        for line in foldBelow.keys { wanted[line, default: 0] += barHeight }
        setRoom(wanted, top: foldAbove == nil ? 0 : barHeight)
    }

    func redraw() {
        textView?.needsDisplay = true
        gutter?.needsDisplay = true
    }

    // MARK: Heights

    /// A fold bar's height: a line and a little room.
    private var barHeight: CGFloat { RemovedLines.lineHeight + theme.spacing.s }

    /// The text's width, which the removed lines wrap at too.
    var textWidth: CGFloat { textView?.textContainer?.size.width ?? 0 }

    /// The room under a line: its cards and fold's bar, and the removed lines drawn there. Those are measured when the
    /// line is laid out, so a width change, which lays the text out again, measures only what's near the view.
    private func roomUnder(_ line: Int) -> CGFloat {
        (room[line] ?? 0) + (removedBelow[line]?.height(width: textWidth) ?? 0)
    }

    /// The room above the first line: the fold's bar and the lines removed before it.
    var topRoom: CGFloat { topBar + (removedAbove?.height(width: textWidth) ?? 0) }

    /// Grows a line's first fragment by the room above it and its last one by the room under it (the used rect
    /// too, so the text view's height takes it in, even after the last line).
    func grow(_ lineFragmentRect: UnsafeMutablePointer<NSRect>, used lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
              baselineOffset: UnsafeMutablePointer<CGFloat>, characters: NSRange) -> Bool {
        guard topBar > 0 || removedAbove != nil || !lineByEnd.isEmpty else { return false }
        var changed = false
        let topRoom = characters.location == 0 ? topRoom : 0
        if topRoom > 0 {
            lineFragmentRect.pointee.size.height += topRoom
            lineFragmentUsedRect.pointee.size.height += topRoom
            baselineOffset.pointee += topRoom
            changed = true
        }
        if let line = lineByEnd[NSMaxRange(characters)] {
            let extra = roomUnder(line)
            lineFragmentRect.pointee.size.height += extra
            lineFragmentUsedRect.pointee.size.height += extra
            changed = true
        }
        return changed
    }

    /// Sets the cards' and folds' room under each line and above the first, laying out again only the lines whose room
    /// changed (also by their removed lines).
    private func setRoom(_ new: [Int: CGFloat], top: CGFloat) {
        guard new != room || top != topBar || !removedChanged.isEmpty, let textView, let layout = textView.layoutManager else { return }
        var changed = Set(new.keys).union(room.keys).filter { new[$0] != room[$0] }.union(removedChanged)
        if top != topBar { changed.insert(0) }
        room = new
        topBar = top
        removedChanged = []
        lineByEnd = [:]
        for line in Set(new.keys).union(removedBelow.keys) {
            guard let range = self.range(of: line), range.length > 0 else { continue }
            lineByEnd[NSMaxRange(range)] = line
        }
        for line in changed {
            guard let range = self.range(of: line), range.length > 0 else { continue }
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        redraw()
    }

    // MARK: Where things are, in text view coordinates

    /// Line `line`'s characters. While the text is being replaced the index may be ahead of the text view: held to its text.
    func range(of line: Int) -> NSRange? {
        guard let textView, let range = index.range(of: line) else { return nil }
        let length = (textView.string as NSString).length
        guard range.location <= length else { return nil }
        return NSRange(location: range.location, length: min(NSMaxRange(range), length) - range.location)
    }

    /// Where line `line`'s text is in the text view, without the room above or under it; nil for a line that
    /// isn't there (or the empty one after a last line break).
    func lineRect(_ line: Int) -> NSRect? {
        guard let textView, let layout = textView.layoutManager,
              let range = range(of: line), range.length > 0
        else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let first = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let last = glyphs.length == 1 ? first : layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        let top = first.minY + (line == 0 ? topRoom : 0)
        let bottom = last.maxY - roomUnder(line)
        let origin = textView.textContainerOrigin
        return NSRect(x: 0, y: top + origin.y, width: textView.bounds.width, height: max(0, bottom - top))
    }

    /// The lines whose text or room meets `rect` (text view coordinates).
    func lines(in rect: NSRect) -> ClosedRange<Int>? {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer,
              (textView.string as NSString).length > 0 else { return nil }
        let origin = textView.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = index.line(at: characters.location)
        return first...max(first, index.line(at: max(characters.location, NSMaxRange(characters) - 1)))
    }

    /// Where each fold bar meeting `lines` is drawn, in text view coordinates: above the first line over its
    /// removed lines, under a line after its cards and removed lines.
    func foldRects(_ lines: ClosedRange<Int>) -> [(Range<Int>, NSRect)] {
        guard let textView, foldAbove != nil || !foldBelow.isEmpty else { return [] }
        var rects: [(Range<Int>, NSRect)] = []
        if let above = foldAbove, lines.contains(0), let first = lineRect(0) {
            rects.append((above, NSRect(x: 0, y: first.minY - topRoom, width: textView.bounds.width, height: barHeight)))
        }
        for line in lines {
            guard let fold = foldBelow[line], let text = lineRect(line) else { continue }
            let removed = removedBelow[line]?.height(width: textWidth) ?? 0
            rects.append((fold, NSRect(x: 0, y: text.maxY + (cards[line] ?? 0) + removed, width: textView.bounds.width,
                                       height: barHeight)))
        }
        return rects
    }

    /// Where each removed block meeting `lines` is drawn, in text view coordinates.
    func removedRects(_ lines: ClosedRange<Int>) -> [(RemovedLines, NSRect)] {
        guard let textView else { return [] }
        var rects: [(RemovedLines, NSRect)] = []
        if let above = removedAbove, lines.contains(0), let first = lineRect(0) {
            let height = above.height(width: textWidth)
            rects.append((above, NSRect(x: 0, y: first.minY - height, width: textView.bounds.width, height: height)))
        }
        for line in lines {
            guard let block = removedBelow[line], let text = lineRect(line) else { continue }
            let height = block.height(width: textWidth)
            rects.append((block, NSRect(x: 0, y: text.maxY + (cards[line] ?? 0), width: textView.bounds.width, height: height)))
        }
        return rects
    }

    /// Where the removed lines and fold bars meeting `rect` are drawn: the selection isn't filled over them.
    func drawnFrames(in rect: NSRect) -> [NSRect] {
        guard removedAbove != nil || !removedBelow.isEmpty || foldAbove != nil || !foldBelow.isEmpty,
              let lines = lines(in: rect) else { return [] }
        return removedRects(lines).map(\.1) + foldRects(lines).map(\.1)
    }
}
