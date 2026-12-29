import AppKit

/// What the user reads, and the place it has on screen: the end, or a row. Taken before the table's rows change and restored
/// after, so nothing being read moves. When to do which is the coordinator's.
@MainActor
final class TranscriptScrollPosition {
    weak var table: NSTableView?

    /// What the user reads: the end, or the first visible row and how far its top sits above the clip's.
    enum ReadingAnchor { case end, row(Int, offset: CGFloat) }

    func currentAnchor() -> ReadingAnchor {
        guard let table, let clip = table.enclosingScrollView?.contentView, !isAtEnd else { return .end }
        let row = table.rows(in: table.visibleRect).lowerBound
        guard row < table.numberOfRows else { return .end }
        return .row(row, offset: table.rect(ofRow: row).minY - clip.bounds.minY)
    }

    /// Whether a row has its own height, not one it was given until it's shown.
    var isMeasured: (Int) -> Bool = { _ in true }

    /// The user scrolled up last, not down. The app's own moves don't count.
    private(set) var goesUp = false
    private var lastY: CGFloat = 0

    /// False: it was the app that moved it (`scroll(to:)`), or it didn't move.
    func scrolled() -> Bool {
        guard let y = table?.enclosingScrollView?.contentView.bounds.minY, abs(y - lastY) > 0.5 else { return false }
        goesUp = y < lastY
        lastY = y
        return true
    }

    private func scroll(to y: CGFloat, _ scroll: NSScrollView) {
        lastY = y
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// What stays put while `rows` change height: a visible row that isn't one of them, and has its own height already. Holding
    /// the top row when it was the one growing (a row just scrolled into view from above) pushed down everything the user was
    /// reading; holding one above it that was still to be measured did the same. The end only when it's exactly there: a
    /// scroll that has just left it isn't pulled back.
    /// `shown`: the rows change because a scroll has just shown them. Then it's the row at the side the scroll came from, on
    /// screen or, after a fast one, just out of view: what was read last.
    func currentAnchor(changing rows: IndexSet, shown: Bool = false) -> ReadingAnchor {
        guard let table, let scroll = table.enclosingScrollView else { return .end }
        let clip = scroll.contentView.bounds
        if abs(endOrigin - clip.minY) <= 1 { return .end }
        let range = table.rows(in: table.visibleRect)
        let visible = range.lowerBound..<max(range.lowerBound, min(range.upperBound, table.numberOfRows))
        func holds(_ row: Int) -> Bool { row >= 0 && row < table.numberOfRows && !rows.contains(row) && isMeasured(row) }
        let above = visible.lowerBound - 1, below = visible.upperBound
        let held = shown && goesUp ? visible.last(where: holds) ?? [below, above].first(where: holds)
            : visible.first(where: holds) ?? [above, below].first(where: holds)
        guard let row = held ?? visible.first else { return .end }
        return .row(row, offset: table.rect(ofRow: row).minY - clip.minY)
    }

    func restore(_ anchor: ReadingAnchor) {
        guard let table, let scroll = table.enclosingScrollView else { return }
        switch anchor {
        case .end:
            scrollToEnd()
        case .row(let row, let offset):
            guard row < table.numberOfRows else { return }
            let y = table.rect(ofRow: row).minY - offset
            guard abs(scroll.contentView.bounds.minY - y) > 0.5 else { return }
            self.scroll(to: y, scroll)
        }
    }

    /// Where the rows end. A table whose rows don't fill the room is as tall as the room, and stays so when the room
    /// shrinks (the approval card floats in with the composer), so its own end is only theirs when they fill it.
    private var rowsEnd: CGFloat {
        guard let table, let clip = table.enclosingScrollView?.contentView else { return 0 }
        guard table.frame.height <= clip.bounds.height else { return table.frame.maxY }
        return table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
    }

    /// The clip view's origin at the end: the rows' end just above the bottom inset, or their top below the top one.
    var endOrigin: CGFloat {
        guard let scroll = table?.enclosingScrollView else { return 0 }
        let insets = scroll.contentInsets
        return max(rowsEnd - scroll.contentView.bounds.height + insets.bottom, -insets.top)
    }

    /// Scrolled past an end: it's bouncing.
    var isPastAnEnd: Bool {
        guard let scroll = table?.enclosingScrollView else { return false }
        let y = scroll.contentView.bounds.minY
        return y < -scroll.contentInsets.top - 1 || y > endOrigin + 1
    }

    /// Back between the ends, when rows that turned out shorter left nothing where the view is.
    func stayInside() {
        guard let scroll = table?.enclosingScrollView else { return }
        let clip = scroll.contentView, y = max(-scroll.contentInsets.top, min(clip.bounds.minY, endOrigin))
        guard abs(clip.bounds.minY - y) > 0.5 else { return }
        self.scroll(to: y, scroll)
    }

    /// To the very end of the document. (`scrollRowToVisible` on the last row only brings its top into view
    /// when it's taller than the viewport: a long reply streaming in stopped following, then jumped at the end.)
    func scrollToEnd() {
        guard let table, let scroll = table.enclosingScrollView else { return }
        let clip = scroll.contentView
        let y = endOrigin
        guard abs(clip.bounds.minY - y) > 0.5 else { return }
        self.scroll(to: y, scroll)
    }

    var isAtEnd: Bool {
        guard let table, let clip = table.enclosingScrollView?.contentView else { return true }
        return clip.bounds.maxY >= rowsEnd - 40
    }
}
