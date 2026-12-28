import AppKit

/// What stays in view while the code view's text is replaced, and the line it's asked to show.
@MainActor
final class CodeScrollPlace {
    private let room: CodeLineRoom
    private var revealed: Int?

    init(room: CodeLineRoom) { self.room = room }

    /// A place to keep in view while the text is replaced: a file line and how far below the view's top its text
    /// starts, or the scroll position.
    private enum Anchor {
        case line(Int, CGFloat)
        /// How far the view is scrolled from the text's start: the gutter's width (an inset) may change with the text.
        case origin(NSPoint)
    }

    /// Kept in view once the replaced text has its room (`restoreAnchor`), and the one a fold's click asks for.
    private var anchor: Anchor?
    private var clickAnchor: Anchor?

    /// Before the text is replaced. Other lines folded: the line at the top stays, or the ones above a clicked fold (laying out
    /// the text up to it, short while folded). A new version alone keeps the scroll position: laying out a long file up to the
    /// line would cost seconds on every reload. Another file starts at its top.
    func textWillChange(sameFile: Bool, foldsChange: Bool) {
        let origin = (room.textView?.enclosingScrollView?.contentView).map {
            NSPoint(x: $0.bounds.origin.x + $0.contentInsets.left, y: $0.bounds.origin.y)
        }
        let line = foldsChange ? clickAnchor ?? topAnchor() : nil
        anchor = sameFile ? line ?? origin.map(Anchor.origin) : nil
        if !sameFile { revealed = nil }
    }

    /// A fold's click is answered, or wasn't.
    func forgetClick() { clickAnchor = nil }

    /// The lines above a fold's bar stay where they are once its lines show. False when there's no view.
    func keepAbove(fold: Range<Int>) -> Bool {
        guard let clip = room.textView?.enclosingScrollView?.contentView else { return false }
        if fold.lowerBound > 0, let line = room.text.shownLine(fold.lowerBound - 1), let rect = room.lineRect(line) {
            clickAnchor = .line(fold.lowerBound - 1, rect.minY - clip.bounds.minY)
        } else {
            clickAnchor = .origin(clip.bounds.origin)
        }
        return true
    }

    /// The file line at the top of the view and how far below the view's top its text starts.
    private func topAnchor() -> Anchor? {
        guard let textView = room.textView, let clip = textView.enclosingScrollView?.contentView,
              let lines = room.lines(in: textView.visibleRect) else { return nil }
        for line in lines {
            guard let rect = room.lineRect(line), rect.maxY > clip.bounds.minY else { continue }
            return .line(room.text.fileLine(line), rect.minY - clip.bounds.minY)
        }
        return nil
    }

    /// Scrolls the anchor kept while the text was replaced back to where it was.
    func restore() {
        guard let anchor, let textView = room.textView, let layout = textView.layoutManager,
              let clip = textView.enclosingScrollView?.contentView else { return }
        self.anchor = nil
        switch anchor {
        case .origin(let origin):
            clip.scroll(to: NSPoint(x: origin.x - clip.contentInsets.left, y: origin.y))
        case .line(let file, let offset):
            let line = min(room.text.shownLine(atOrAfter: file), max(0, room.index.count - 1))
            guard let range = room.range(of: line) else { return }
            // Non-contiguous layout only estimates where text it hasn't laid out sits.
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
            guard let rect = room.lineRect(line) else { return }
            let y = max(0, min(rect.minY - offset, textView.bounds.height - clip.bounds.height))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        }
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Scrolls `line` (1-based) into the middle of the view, once per token, when it's there.
    func reveal(line: Int, token: Int) {
        guard revealed != token, let storage = room.textView?.textStorage,
              let range = room.range(of: room.text.shownLine(atOrAfter: line - 1)),
              storage.length > 0 else { return }
        revealed = token
        scroll(to: range, token: token, attempts: 20)
    }

    /// Centres `range`'s first line. A view that just appeared (a sheet's preview) may not have its size yet:
    /// the scroll waits for a height, a little at a time, and gives up when another reveal or text came.
    private func scroll(to range: NSRange, token: Int, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempts == 20 ? 0 : 0.03)) { [weak self] in
            guard let self, self.revealed == token, let textView = self.room.textView, let layout = textView.layoutManager,
                  let clip = textView.enclosingScrollView?.contentView, range.location < (textView.string as NSString).length
            else { return }
            let visible = clip.bounds.height
            guard visible > 0 && textView.bounds.width > 0 || attempts <= 0 else {
                self.scroll(to: range, token: token, attempts: attempts - 1)
                return
            }
            // Non-contiguous layout only estimates where text it hasn't laid out sits: lay out up to the line,
            // or the scroll lands lines away from it.
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            // And the screen around it: the text view is only as tall as what's laid out, and the scroll is held to that.
            if let container = textView.textContainer {
                layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: line.midY - visible / 2, width: line.width, height: visible), in: container)
                textView.sizeToFit()
            }
            let y = line.midY + textView.textContainerOrigin.y - visible / 2
            let top = max(0, min(y, textView.bounds.height - visible))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
            textView.enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }
}
