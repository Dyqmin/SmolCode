import AppKit
import Layouts
import ReadModel

/// What a change of the transcript's width does to its rows: which are measured now, which keep a height until later, and
/// what the user reads kept in place meanwhile. A live resize lays out only the rows on screen and freezes the rest.
@MainActor
final class TranscriptResize: NSObject {
    private typealias ReadingAnchor = TranscriptScrollPosition.ReadingAnchor

    private var transcript: TranscriptModel
    private let heights: TranscriptRowHeights
    private let position: TranscriptScrollPosition
    private var table: NSTableView? { position.table }
    /// The window's layout is done after a change of width, and what the user reads is back in place.
    var onSettled: () -> Void = {}

    init(transcript: TranscriptModel, heights: TranscriptRowHeights, position: TranscriptScrollPosition) {
        self.transcript = transcript
        self.heights = heights
        self.position = position
    }

    // MARK: For the coordinator's own changes

    /// The table goes on with another transcript, whose heights are its own.
    func show(_ new: TranscriptModel) {
        transcript = new
        staleQueue.removeAll()
        pendingAnchor = nil
        liveAnchor = nil
        liveRows = []
        remeasuredWidth = heights.width
    }

    /// Before rows are measured outside the table's question.
    func useLayoutWidth() {
        if !resizePending, !frozen, abs(layoutWidth - heights.width) > 0.5 { heights.invalidate(width: layoutWidth) }
    }

    /// Every height is gone (another theme): nothing is left to measure again.
    func heightsRemoved() { staleQueue.removeAll() }

    /// The rows are others: the stale ones are queued by their new indexes.
    func rowsReplaced() {
        guard let table, !staleQueue.isEmpty else { return }
        queueStale(around: table.rows(in: table.visibleRect).lowerBound)
    }

    /// The table forgot its rows' heights. While a resize goes on, it's made to ask about every row again, what the user
    /// reads kept in place.
    func tableReloaded() {
        guard frozen else { return }
        frozen = false
        freezeHeights()
    }

    /// What stays put while `rows` change height: during a resize, what the resize keeps.
    func anchor(changing rows: IndexSet) -> TranscriptScrollPosition.ReadingAnchor {
        (frozen ? liveAnchor : nil) ?? position.currentAnchor(changing: rows, shown: true)
    }

    // MARK: Changes of width

    private var columnWidth: CGFloat { table?.tableColumns.first?.width ?? 600 }

    /// The width rows lay out at. While the scroll view tiles, the column's width before the tile.
    var layoutWidth: CGFloat { heights.layoutWidth(column: widthBeforeTile ?? columnWidth) }

    /// The column's width before the scroll view's tile going on changed it (`TranscriptScrollView.isTiling`).
    private var widthBeforeTile: CGFloat?

    /// During a live resize (or a panel resize handle's drag) only the visible rows are re-measured; the rest
    /// keep their old heights until the resize ends (`liveResizeEnded`, `panelDragEnded`). Re-measuring every
    /// row on every frame made resizing lag on long transcripts.
    private var resizePending = false
    /// The width `remeasureAll` last applied (`heights.width` also moves when a row is measured at a new width).
    private var remeasuredWidth: CGFloat = -1

    /// A resize goes on, or its end is still to come.
    var isResizing: Bool { frozen || resizePending }

    /// The table's question. `tail`: the rows below the transcript's.
    func height(ofRow row: Int, tail: [TailRow]) -> CGFloat {
        useLayoutWidth()
        if row >= transcript.rows.count {
            let width = layoutWidth
            // A stale index (the table hasn't reloaded the changed rows yet): the reload measures it again.
            guard row - transcript.rows.count < tail.count else { return TranscriptRowHeights.estimate }
            return heights.tailHeight(tail[row - transcript.rows.count], at: width)
        }
        let r = transcript.rows[row], k = heights.key(r)
        if let h = heights.measuredHeight(k) { return h }
        let isTail = row >= transcript.rows.count - TranscriptRowHeights.measuredTail
        let laidOut = liveRows.contains(row)
        // While a resize goes on, only the rows it lays out are measured (`columnResized`): any other
        // row keeps the height the table has, so nothing above what's on screen moves.
        if frozen, !isTail, !laidOut { return heights.staleHeight(k) ?? heights.estimate(r, at: layoutWidth) }
        // Measured at another width: the old height stands in until `remeasureStale` (or showing the row) gets to it.
        if !isTail, !laidOut, let h = heights.staleHeight(k) { return h }
        // Undecoded rows get an estimate; the real height is measured when the row is shown. Not the last
        // rows: that's where new lines land while you watch, and an estimate there shrinks the document for a
        // frame (the view jumps, then jumps back when the real height arrives).
        guard transcript.isDecoded(r) || isTail || laidOut else { return heights.estimate(r, at: layoutWidth) }
        return heights.measure(r, k, at: layoutWidth)
    }

    /// Rows with stale heights, nearest the reading position first.
    private var staleQueue: [Int] = []
    private var remeasureScheduled = false

    /// The table's column went from `old` to the width it has.
    func columnDidResize(from old: NSNumber?) {
        // Inside a tile the column passes through a width it doesn't keep (`TranscriptScrollView.isTiling`).
        // Handled there, the rows on screen were measured at it for nothing, every height went stale, and visible
        // replies' text views were left wrapping at it (`heightInView`). The change is handled once the tile is done.
        if (table?.enclosingScrollView as? TranscriptScrollView)?.isTiling == true {
            if widthBeforeTile == nil {
                widthBeforeTile = old.map { CGFloat($0.doubleValue) } ?? columnWidth
            }
            return
        }
        columnResized()
    }

    /// A tile is done: a change it made to the column is handled now, at the column's final width.
    func scrollViewDidTile() {
        guard let old = widthBeforeTile else { return }
        widthBeforeTile = nil
        if abs(columnWidth - old) > 0.5 { columnResized() }
    }

    private func columnResized() {
        guard let table else { return }
        let width = layoutWidth
        // A panel resize handle's drag counts as a live resize: AppKit doesn't see it as one (ADR 0157).
        if table.inLiveResize || table.window?.inLiveResize == true || PanelDrag.isActive {
            guard abs(width - heights.width) > 0.5 || resizePending else { return }
            if !frozen { freezeHeights() }
            // What the user reads stays put for the whole resize: the end (the visible rows growing pushed it
            // under the composer until the resize ended) or the top visible row.
            let anchor = liveAnchor ?? position.currentAnchor()
            liveAnchor = anchor
            resizePending = true
            let visible = table.rows(in: table.visibleRect)
            let range = IndexSet(integersIn: visible.lowerBound..<min(visible.upperBound + 1, table.numberOfRows))
            liveRows = range
            for i in range where i < transcript.rows.count {
                heights.measureTextOrForget(transcript.rows[i], at: width)
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: range)
            }
            position.restore(anchor)
            return
        }
        // Rows lay out at `layoutWidth`, capped at the readable column: a wider or narrower column above the cap
        // (the window zoomed or tiled, the sidebar or the aside card toggled, the card's shift) changes no
        // height. Re-measuring anyway cost ~0.9 s per change once a long transcript had been read.
        guard abs(width - remeasuredWidth) > 0.5 || resizePending else { return }
        remeasureAll(width: width)
    }

    /// Every row at the new width, keeping what the user reads in place (or the end, if they were there).
    private func remeasureAll(width: CGFloat, anchor given: ReadingAnchor? = nil) {
        guard let table else { return }
        // A column change comes from inside the window's frame change, and the scroll view then puts its clip
        // view back at the old origin: a different place in the re-measured document (narrowing the window and
        // widening it back landed ~40 rows away). So the anchor is restored again once that layout is done, and
        // a second change before then (the aside card's inset follows the window's) keeps the first anchor.
        let anchor = given ?? pendingAnchor ?? position.currentAnchor()
        heights.invalidate(width: width)
        remeasuredWidth = width
        // Now: the rows on screen (and a screen's worth around them). The rest keep their old heights until
        // `remeasureStale` gets to them, nearest first. The table's tail rows too (streaming, pending): a table
        // rebuilt while the window lays out (back from the Changes view) measured them at a provisional width,
        // leaving gaps until something else re-measured them.
        let rows = transcript.rows.count
        let visible = table.rows(in: table.visibleRect.insetBy(dx: 0, dy: -table.visibleRect.height))
        // Both clamped. A running Session's tail (its prompt, the reply streaming in, measured at a provisional width
        // when the table is first made) can fill everything around the end, so the visible rows start past the last
        // transcript row: opening a Session while it worked trapped here. And until `reload` the table can count fewer
        // rows than the transcript.
        var now = IndexSet(integersIn: rows..<max(rows, table.numberOfRows))
        now.insert(integersIn: min(visible.lowerBound, rows)..<min(visible.upperBound, rows))
        for i in now where i < rows {
            let r = transcript.rows[i]
            guard transcript.isDecoded(r) else { continue }
            heights.measure(r, heights.key(r), at: width)
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            table.noteHeightOfRows(withIndexesChanged: now)
        }
        position.restore(anchor)
        queueStale(around: visible.lowerBound)
        if pendingAnchor == nil {
            pendingAnchor = anchor
            DispatchQueue.main.async { [weak self, transcript] in
                guard let self, transcript === self.transcript, let anchor = self.pendingAnchor else { return }
                self.pendingAnchor = nil
                self.position.restore(anchor)
                self.onSettled()
            }
        }
    }

    /// Queues the decoded rows whose heights are stale, nearest `center` first, and starts re-measuring them.
    private func queueStale(around center: Int) {
        let rows = transcript.rows
        let stale = rows.indices.filter { heights.staleHeight(heights.key(rows[$0])) != nil && transcript.isDecoded(rows[$0]) }
        staleQueue = stale.sorted { abs($0 - center) > abs($1 - center) }  // popped from the end: nearest first
        scheduleRemeasure()
    }

    private func scheduleRemeasure() {
        guard !remeasureScheduled, !staleQueue.isEmpty else { return }
        remeasureScheduled = true
        DispatchQueue.main.async { [weak self] in self?.remeasureStale() }
    }

    /// Re-measures stale rows for at most a few milliseconds (then again on the next turn of the run loop), keeping
    /// what the user reads in place: the document's offscreen heights settle over a few frames, with no freeze.
    /// Waits while a live resize or a panel's slide goes on (even one that keeps the width).
    private func remeasureStale() {
        remeasureScheduled = false
        guard let table, !resizePending, !frozen, !PanelDrag.isActive else { return }
        let start = CACurrentMediaTime(), width = layoutWidth
        var changed = IndexSet()
        while let i = staleQueue.popLast() {
            guard i < transcript.rows.count else { continue }
            let r = transcript.rows[i], k = heights.key(r)
            guard let old = heights.takeStale(k), transcript.isDecoded(r) else { continue }
            let h = heights.measure(r, k, at: width)
            if abs(h - old) > 0.5 { changed.insert(i) }
            if CACurrentMediaTime() - start > 0.004 { break }
        }
        if !changed.isEmpty {
            let anchor = position.currentAnchor(changing: changed)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
            position.restore(anchor)
        }
        scheduleRemeasure()
    }

    private var pendingAnchor: ReadingAnchor?
    /// What a live resize keeps in place, from its first re-measure to the one when it ends.
    private var liveAnchor: ReadingAnchor?

    @objc func liveResizeStarted(_ note: Notification) {
        guard !frozen, let window = table?.window, note.object as? NSWindow === window else { return }
        freezeHeights()
    }

    @objc func liveResizeEnded(_ note: Notification) {
        guard let window = table?.window, note.object as? NSWindow === window else { return }
        thawHeights()
    }

    @objc func panelDragEnded(_ note: Notification) {
        thawHeights()
        scheduleRemeasure()  // stale rows waited, also when no width changed
    }

    /// Rows keep their heights while a resize goes on, but for the ones it lays out (ADR 0161): the table is made
    /// to ask about every row now, and gets the same answers until the resize ends.
    private(set) var frozen = false
    /// The rows the resize lays out at its current width: the ones on screen.
    private var liveRows = IndexSet()

    private func freezeHeights() {
        guard let table else { return }
        let anchor = liveAnchor ?? position.currentAnchor()
        liveAnchor = anchor
        frozen = true
        // NSTableView asks about a few hundred rows and estimates the rest from their average, then asks about a
        // stretch of rows when it first needs one (a row's rect, tiling): each answer moves every row after it.
        // In a long transcript a resize landed on such a stretch: the document grew by tens of thousands of
        // points under a still scroll position, and the table made (and measured) the rows it then showed, from
        // the middle of the transcript, for seconds. Asked now, while it only looks heights up, it has nothing
        // left to ask. (`rect(ofRow:)` has it ask about a stretch of about 200 rows around the one asked for.)
        let rows = table.numberOfRows
        for row in stride(from: 0, to: rows, by: 100) { _ = table.rect(ofRow: row) }
        if rows > 0 { _ = table.rect(ofRow: rows - 1) }
        position.restore(anchor)
    }

    private func thawHeights() {
        guard frozen else { return }
        frozen = false
        liveRows = []
        let anchor = liveAnchor
        liveAnchor = nil
        guard resizePending else {
            if let anchor { position.restore(anchor) }
            scheduleRemeasure()  // stale rows waited for the resize
            return
        }
        resizePending = false
        remeasureAll(width: layoutWidth, anchor: anchor)
    }
}
