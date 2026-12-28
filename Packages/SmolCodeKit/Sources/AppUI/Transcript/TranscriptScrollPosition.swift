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

    /// What stays put while `rows` change height: the first visible row that isn't one of them. Holding the top row
    /// when it was the one growing (a row just scrolled into view from above) pushed down everything the user was
    /// reading. The end only when it's exactly there: a scroll that has just left it isn't pulled back.
    func currentAnchor(changing rows: IndexSet) -> ReadingAnchor {
        guard let table, let scroll = table.enclosingScrollView else { return .end }
        let clip = scroll.contentView.bounds
        if abs(endOrigin - clip.minY) <= 1 { return .end }
        let visible = table.rows(in: table.visibleRect)
        let shown = visible.lowerBound..<max(visible.lowerBound, min(visible.upperBound, table.numberOfRows))
        guard let row = shown.first(where: { !rows.contains($0) }) ?? shown.first else { return .end }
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
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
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

    /// To the very end of the document. (`scrollRowToVisible` on the last row only brings its top into view
    /// when it's taller than the viewport: a long reply streaming in stopped following, then jumped at the end.)
    func scrollToEnd() {
        guard let table, let scroll = table.enclosingScrollView else { return }
        let clip = scroll.contentView
        let y = endOrigin
        guard abs(clip.bounds.minY - y) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    var isAtEnd: Bool {
        guard let table, let clip = table.enclosingScrollView?.contentView else { return true }
        return clip.bounds.maxY >= rowsEnd - 40
    }
}
