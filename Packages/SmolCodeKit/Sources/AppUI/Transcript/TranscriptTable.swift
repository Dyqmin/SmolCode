import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SwiftUI

struct TranscriptTable: NSViewRepresentable {
    let transcript: TranscriptModel
    let generation: Int
    /// Re-measures the prompt being edited when its text wraps differently.
    let editingHeight: Int
    /// `PullRequestsModel.titlesVersion`: replies linking a PR are built again when it moves (ADR 0177).
    var pullRequestTitles = 0
    let tail: [TailRow]
    var markers = RowMarkers()
    let runtime: SessionRuntime?
    let theme: Theme
    let reduceMotion: Bool
    /// Read here, not by `TranscriptContent`: as its input they re-ran its body (database and disk checks included) on
    /// every frame of a resize that moved the aside card's column shift.
    @Environment(\.floatingInsets) private var floatingInsets
    let onOpenChange: (String) -> Void
    /// What the action bars do (ADR 0059).
    let intents: TranscriptIntents
    /// A visual's `sendPrompt()` (ADR 0053).
    let onSendPrompt: (String) -> Void
    /// A next step card's answer (ADR 0143).
    var onAnswer: ((String) -> Void)? = nil
    /// Called when the end of the transcript is visible in the key window.
    let onSeenEnd: (ByteOffset) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(transcript: transcript) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.gridStyleMask = []
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Transcript")

        let scroll = TranscriptScrollView()
        scroll.didTile = { [weak coordinator = context.coordinator] in
            coordinator?.resize.scrollViewDidTile()
            coordinator?.goToPlace()
        }
        scroll.didHide = { [weak coordinator = context.coordinator] in coordinator?.scrollRested() }
        scroll.theme = theme
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.horizontalScrollElasticity = .none  // the table is never wider than the room inside the insets
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        Self.apply(insets, to: scroll)
        context.coordinator.insets = insets
        context.coordinator.table = table
        NotificationCenter.default.addObserver(context.coordinator.resize, selector: #selector(TranscriptResize.liveResizeStarted),
                                               name: NSWindow.willStartLiveResizeNotification, object: nil)
        NotificationCenter.default.addObserver(context.coordinator.resize, selector: #selector(TranscriptResize.liveResizeEnded),
                                               name: NSWindow.didEndLiveResizeNotification, object: nil)
        NotificationCenter.default.addObserver(context.coordinator.resize, selector: #selector(TranscriptResize.panelDragEnded),
                                               name: PanelDrag.didEnd, object: nil)
        context.coordinator.onSeenEnd = onSeenEnd
        context.coordinator.builder.intents = intents
        setActions(of: context.coordinator.builder)
        context.coordinator.builder.theme = theme
        context.coordinator.opened(pullRequestTitles: pullRequestTitles)
        context.coordinator.reload(scrollToEnd: true)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        if ScrollTrace.isOn {
            table.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.tableFrameChanged),
                                                   name: NSView.frameDidChangeNotification, object: table)
        }
        context.coordinator.frameLog = FrameLog(view: scroll)
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.leave() }

    private func setActions(of builder: TranscriptRowBuilder) {
        builder.onOpenChange = onOpenChange
        builder.onSendPrompt = onSendPrompt
        builder.onAnswer = onAnswer
    }

    /// The table takes the room it's given. Without this, SwiftUI sized the scroll view through Auto Layout on every
    /// layout pass (adding and removing constraints down to the rows' hosting views): a share of every frame of a resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func apply(_ insets: FloatingInsets, to scroll: NSScrollView) {
        (scroll as? TranscriptScrollView)?.floating = insets
    }

    /// The insets the scroll view applies: the overlay's width isn't one of them.
    private var insets: FloatingInsets {
        var i = floatingInsets
        i.width = 0
        return i
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        let switches = c.transcript !== transcript
        if switches { c.leave() }  // before anything moves
        if c.insets != insets {
            let pinned = !switches && c.position.isAtEnd
            c.insets = insets
            Self.apply(insets, to: scroll)
            if pinned { c.position.scrollToEnd() }
        }
        if switches {
            c.builder.theme = theme
            c.builder.runtime = runtime
            c.builder.intents = intents
            c.builder.markers = markers
            c.editingHeight = editingHeight
            c.reduceMotion = reduceMotion
            c.onSeenEnd = onSeenEnd
            setActions(of: c.builder)
            (scroll as? TranscriptScrollView)?.theme = theme
            c.show(transcript, tail: tail, pullRequestTitles: pullRequestTitles)
            return
        }
        let themeChanged = c.builder.theme != theme  // rows are hosted views built with the theme: rebuild them
        if themeChanged { c.forgetHeights() }
        c.builder.theme = theme
        (scroll as? TranscriptScrollView)?.theme = theme
        c.reduceMotion = reduceMotion
        c.onSeenEnd = onSeenEnd
        c.builder.runtime = runtime
        let rewindChanged = c.builder.intents.canRewind != intents.canRewind
        c.builder.intents = intents
        // When the rows changed, the table still counts the old ones until `reload`. Anything here that reads its
        // geometry (`isAtEnd`) lays it out against the new rows, so indexes are guarded in the data source, and
        // nothing below asks for rows by their new index before the reload.
        let reloads = c.generation != generation || rewindChanged || themeChanged
        if c.editingHeight != editingHeight {
            c.editingHeight = editingHeight
            if !reloads { c.remeasureEditing() }
        }
        // Rows whose height may change though the transcript's lines didn't.
        var remeasured = Set<ByteOffset>()
        if c.builder.markers != markers, reloads {
            remeasured = c.builder.markers.rows.union(markers.rows)
            c.builder.markers = markers  // drawn with the changed rows below
        } else if c.builder.markers != markers {
            let changed = c.builder.markers.rows.union(markers.rows)
            // Side chats arrive after the transcript: a marker under the last row makes it taller, so a view
            // at the end stays there (else the marker sat half under the composer until something re-laid out).
            let pinned = c.position.isAtEnd
            c.builder.markers = markers
            c.reloadRows(changed)
            if pinned { c.position.scrollToEnd() }
        }
        if c.pullRequestTitles != pullRequestTitles {
            c.pullRequestTitles = pullRequestTitles
            if reloads {
                remeasured.formUnion(transcript.rowsLinkingPullRequests())
            } else {
                let pinned = c.position.isAtEnd
                c.reloadRows(transcript.rowsLinkingPullRequests())
                if pinned { c.position.scrollToEnd() }
            }
        }
        if themeChanged {
            c.tail = tail
            c.reload(scrollToEnd: c.position.isAtEnd)
        } else if reloads {
            c.rowsChanged(tail: tail, remeasured: remeasured)
        } else if c.tail != tail {
            c.updateTail(tail)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private(set) var transcript: TranscriptModel
        let builder: TranscriptRowBuilder
        let heights: TranscriptRowHeights
        let position = TranscriptScrollPosition()
        let ahead = TranscriptRowsAhead()
        let resize: TranscriptResize
        weak var table: NSTableView? { didSet { position.table = table; ahead.view = table } }
        var generation = -1
        private var contentID: Int?
        var reduceMotion = false
        var insets = FloatingInsets()
        var editingHeight = 0
        var pullRequestTitles = 0
        var tail: [TailRow] = [] {
            didSet { builder.tailHasMessage = tail.contains { if case .message = $0 { true } else { false } } }
        }
        private var pendingHeightRows = IndexSet()

        init(transcript: TranscriptModel) {
            self.transcript = transcript
            builder = TranscriptRowBuilder(transcript: transcript)
            heights = TranscriptRowHeights(builder: builder)
            resize = TranscriptResize(transcript: transcript, heights: heights, position: position)
            super.init()
            position.isMeasured = { [weak self] in self?.isMeasured($0) ?? true }
            ahead.next = { [weak self] in self?.nextUnmeasured(within: $0) }
            ahead.measure = { [weak self] in self?.measure($0) }
            ahead.measured = { [weak self] in
                self?.pendingHeightRows.formUnion($0)
                self?.flushHeights()
            }
            ahead.rested = { [weak self] in self?.scrollRested() }
            resize.onSettled = { [weak self] in self?.trace("remeasured") }
            builder.toggle = { [weak self] row, animated, change in self?.toggle(row, animated: animated, change) }
            builder.visualHeightChanged = { [weak self] in self?.visualHeightChanged($0, $1) }
        }

        // MARK: One transcript after another

        /// Where the transcript opens, until its rows and the table's size are there to go to it.
        private var opensAt: ReadingPlaces.Place?

        /// The view moves with the other transcript's length: until it's laid out, no move is the user's scroll.
        private var isOpening: Bool { opening != nil }
        /// Which one: a quick switch further starts another before this one is done.
        private var opening: Int?
        private var openings = 0

        /// The table goes on with another transcript, in the cells it has. Building a table and its cells for each Session took
        /// most of a switch.
        func show(_ new: TranscriptModel, tail newTail: [TailRow], pullRequestTitles: Int) {
            transcript = new
            builder.transcript = new
            tail = newTail
            opened(pullRequestTitles: pullRequestTitles)
            resize.show(new)
            generation = -1
            openings += 1
            opening = openings
            reload(scrollToEnd: true)
            table?.needsLayout = true  // the rows' views come with this frame: after a reload alone it was drawn once without any
        }

        /// Takes back what was measured of the transcript, as far as it still holds, and where it was left.
        func opened(pullRequestTitles titles: Int) {
            pullRequestTitles = titles
            heights.known = transcript.measured.flatMap { $0.theme == builder.theme && $0.contentID == transcript.contentID ? $0 : nil } ?? .init()
            if heights.known.pullRequestTitles != titles {
                let linking = transcript.rowsLinkingPullRequests()
                for row in transcript.rows where linking.contains(row.id) { heights.forget(row) }
            }
            transcript.measured = nil
            opensAt = transcript.place
        }

        /// The transcript goes: what was measured of it and where it was read stay with it.
        func leave() {
            scrollRested()
            builder.hover.removeAll()
            pendingHeightRows.removeAll()
            heights.known.theme = builder.theme
            heights.known.contentID = contentID ?? 0  // what the table showed, not what the file holds by now
            heights.known.pullRequestTitles = pullRequestTitles
            transcript.measured = heights.known
            guard opensAt == nil, !shownRows.isEmpty else { return }  // left before it was there
            if contentID == transcript.contentID, let revision = transcript.revision,
               case .row(let row, let offset) = position.currentAnchor(changing: []), row < shownRows.count {
                transcript.place = .init(revision: revision, row: shownRows[row].id, offset: offset,
                                          followed: position.isAtEnd ? shownRows.last : nil)
            } else {
                transcript.place = nil
            }
        }

        /// To the row it was left at, once there are rows and room to show them. The rows that fill the screen from there are measured
        /// first: with estimates it would open a little off and then settle.
        @discardableResult
        func goToPlace() -> Bool {
            guard let place = opensAt, let table, let clip = table.enclosingScrollView?.contentView, clip.bounds.height > 1,
                  !shownRows.isEmpty, generation == transcript.generation else { return false }
            opensAt = nil
            guard transcript.revision?.continues(place.revision) == true, place.followed == nil || place.followed == shownRows.last, let row = shownRows.firstIndex(where: { $0.id == place.row }) else { return false }
            resize.useLayoutWidth()
            var filled = place.offset, measured = IndexSet()
            for i in row..<shownRows.count where filled < clip.bounds.height {
                let r = shownRows[i], k = heights.key(r)
                if heights.measuredHeight(k) == nil { measured.insert(i) }
                filled += heights.measuredHeight(k) ?? heights.measure(r, k, at: resize.layoutWidth)
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: measured)
            }
            position.restore(.row(row, offset: place.offset))
            position.stayInside()
            return true
        }

        /// Rows whose markers changed: re-measured and redrawn in place.
        func reloadRows(_ ids: Set<ByteOffset>) {
            guard let table else { return }
            let indexes = IndexSet(transcript.rows.indices.filter { ids.contains(transcript.rows[$0].id) })
            guard !indexes.isEmpty else { return }
            table.noteHeightOfRows(withIndexesChanged: indexes)
            table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
        }

        func remeasureEditing() {
            guard let table, let id = transcript.editing, let index = transcript.rows.firstIndex(where: { $0.id == id }) else { return }
            heights.forget(transcript.rows[index])
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            }
        }

        /// Spacing and type may differ: nothing measured with the old theme holds.
        /// What they were measured from is gone: another theme, or another conversation in the same file.
        func forgetHeights() {
            heights.removeAll()
            resize.heightsRemoved()
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { resize.height(ofRow: row, tail: tail) }

        func tableViewColumnDidResize(_ notification: Notification) { resize.columnDidResize(from: notification.userInfo?["NSOldWidth"] as? NSNumber) }

        /// The transcript's rows the table was last told about.
        private var shownRows: [TranscriptRow] = [] {
            didSet { (table?.enclosingScrollView as? TranscriptScrollView)?.shown = (ObjectIdentifier(transcript), shownRows.count) }
        }

        /// The transcript changed (lines arrived, a turn started or ended). When only its end did, the table hears about
        /// those rows alone: the others keep their cells and the heights the table has (it forgets every height on a
        /// reload), and the cells there are get their rows' new look in place: what a row shows also depends on the rows
        /// after it (its bar, the files changed, the running step).
        func rowsChanged(tail new: [TailRow], remeasured: Set<ByteOffset> = []) {
            let rows = transcript.rows, oldTail = tail
            if opensAt != nil, shownRows.isEmpty {  // its first rows
                tail = new
                return reload(scrollToEnd: true)
            }
            if generation != -1, contentID != transcript.contentID { forgetHeights() }
            guard let table, generation != -1, contentID == transcript.contentID, !resize.frozen, table.numberOfRows == shownRows.count + oldTail.count,
                  let update = TranscriptRowsUpdate(from: shownRows, tail: oldTail, to: rows, tail: new) else {
                let pinned = position.isAtEnd
                tail = new
                reload(scrollToEnd: pinned)
                return
            }
            let pinned = position.isAtEnd
            // What the user reads stays put, wherever its row is afterwards.
            var anchor = position.currentAnchor(changing: update.changing)
            if case .row(let row, let offset) = anchor { anchor = .row(update.index(after: row), offset: offset) }
            generation = transcript.generation
            shownRows = rows
            tail = new
            heights.trim(rowCount: transcript.rows.count)

            let removed = update.removed, added = update.added
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                if !removed.isEmpty || !added.isEmpty {
                    table.beginUpdates()
                    table.removeRows(at: removed, withAnimation: [])
                    table.insertRows(at: added, withAnimation: [])
                    table.endUpdates()
                }
                var noted = IndexSet(integersIn: max(0, update.same - TranscriptRowHeights.measuredTail)..<update.kept)
                noted.formUnion(update.keptTailRows)
                if !remeasured.isEmpty {
                    for i in 0..<update.kept where remeasured.contains(rows[i].id) { noted.insert(i) }
                }
                var otherKind = IndexSet()
                table.enumerateAvailableRowViews { view, row in
                    guard !added.contains(row), let cell = view.view(atColumn: 0) as? HostingCell else { return }
                    if row >= rows.count {
                        let i = row - rows.count
                        if i < update.keptTail, oldTail[i] != new[i] { cell.set(builder.tailCell(new[i])) }
                    } else if row >= 0 {
                        noted.insert(row)
                        if cell.identifier == builder.kind(of: rows[row]).cell {
                            cell.set(builder.rowView(rows[row]))
                        } else {
                            otherKind.insert(row)
                        }
                    }
                }
                if !otherKind.isEmpty { table.reloadData(forRowIndexes: otherKind, columnIndexes: [0]) }
                table.noteHeightOfRows(withIndexesChanged: noted)
            }
            if pinned {
                position.scrollToEnd()
                DispatchQueue.main.async { [weak self] in self?.scrolled() }
            } else {
                position.restore(anchor)
            }
            trace("rows")
        }

        func reload(scrollToEnd: Bool) {
            guard let table else { return }
            let old = generation
            generation = transcript.generation
            contentID = transcript.contentID
            shownRows = transcript.rows
            heights.trim(rowCount: transcript.rows.count)
            resize.rowsReplaced()
            // NSTableView forgets every row's height on a reload and estimates again the rows it hasn't asked about
            // (all but a few hundred), so the clip view's origin then lands somewhere else: what the user reads is put
            // back (ADR 0161). New lines arrive while a turn runs, so this was a jump for anyone reading further up.
            let anchor = old == -1 ? .end : position.currentAnchor()
            table.reloadData()
            resize.tableReloaded()
            defer { trace("reload") }
            if scrollToEnd || old == -1 {
                if !goToPlace() { position.scrollToEnd() }
                DispatchQueue.main.async { [weak self, opening] in
                    self?.scrolled()
                    if self?.opening == opening { self?.opening = nil }
                }
            } else if !resize.frozen {
                position.restore(anchor)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { transcript.rows.count + tail.count }

        /// Streaming updates touch only the tail rows; persisted rows keep their cells and heights.
        func updateTail(_ new: [TailRow]) {
            guard let table else { tail = new; return }
            let pinned = position.isAtEnd
            let base = transcript.rows.count
            let oldCount = tail.count
            let hadMessage = builder.tailHasMessage
            // The same rows with new content (a reply streaming in): their cells get it in place. Reloading them made
            // AppKit rebuild the row's key view loop and lay the cell out at once, at its old height, before the
            // height changed and it was laid out again.
            if oldCount == new.count, zip(tail, new).allSatisfy({ $0.id == $1.id }) {
                let old = tail
                tail = new
                let changed = IndexSet(new.indices.filter { old[$0] != new[$0] }.map { base + $0 })
                guard !changed.isEmpty else { return }
                for row in changed {
                    (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HostingCell)?
                        .set(builder.tailCell(new[row - base]))
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: changed)
                }
                if pinned { position.scrollToEnd() }
                trace("tail")
                return
            }
            tail = new
            if oldCount != new.count {
                table.noteNumberOfRowsChanged()
            }
            // The last row's reply bar shows again (or hides) when a streaming reply comes or goes.
            if hadMessage != builder.tailHasMessage, let last = transcript.rows.last {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    reloadRows([last.id])
                }
            }
            let range = IndexSet(integersIn: base..<(base + new.count))
            table.reloadData(forRowIndexes: range, columnIndexes: [0])
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: range)
            }
            // Anchored scroll: stay at the end if the user was there; otherwise don't move what they're reading.
            if pinned { position.scrollToEnd() }
            trace("tail")
        }

        var onSeenEnd: ((ByteOffset) -> Void)?
        /// Frame timing while the transcript is shown (`-frameLogPath`, debug).
        var frameLog: FrameLog?

        /// lastSeenOffset advances only when the end is actually on screen in the key window (read-model.md).
        @objc func tableFrameChanged() { trace("frame") }

        /// One line of the scroll trace (`-scrollTracePath`, debug): where the end and the last prompt are.
        private var shownPending = false

        func trace(_ event: String) {
            guard ScrollTrace.isOn, let table, let scroll = table.enclosingScrollView else { return }
            // Plus one "shown" sample after this run loop pass: the state that was committed to the screen.
            if event != "shown", !shownPending {
                shownPending = true
                DispatchQueue.main.async { [weak self] in
                    self?.shownPending = false
                    self?.trace("shown")
                }
            }
            let clip = scroll.contentView.bounds
            let gap = position.endOrigin - clip.minY
            let lastPrompt = transcript.rows.lastIndex { if case .prompt = $0 { true } else { false } }
            let promptY = lastPrompt.map { table.rect(ofRow: $0).minY - clip.minY }
            // The row at the top of the reading area (below the top inset) and how far its top sits above it.
            let readTop = clip.minY + scroll.contentInsets.top
            let top = table.row(at: NSPoint(x: 1, y: readTop))
            ScrollTrace.write(event: event, rows: transcript.rows.count, tail: tail.map(\.id), docHeight: table.frame.height,
                              clipY: clip.minY, gapBelowEnd: gap, lastPrompt: lastPrompt, lastPromptY: promptY,
                              top: top, topY: top >= 0 ? readTop - table.rect(ofRow: top).minY : 0)
        }

        /// While the user scrolls, no other row shows its action bar and the pointer keeps its look, in the whole window: rows slide by under it,
        /// and to set its look AppKit asked the window server on every frame which window it's over, 3 ms of waiting.
        private var isScrolling = false {
            didSet {
                guard isScrolling != oldValue else { return }
                builder.hover.isScrolling = isScrolling
                if isScrolling {
                    stillWindow = table?.window
                    stillWindow?.disableCursorRects()
                } else {
                    stillWindow?.enableCursorRects()
                    stillWindow?.lookUnderPointer()
                }
            }
        }
        private weak var stillWindow: NSWindow?

        /// Or the transcript was hidden: its clock stands still then.
        func scrollRested() { isScrolling = false }

        isolated deinit { if isScrolling { stillWindow?.enableCursorRects() } }

        @objc func scrolled() {
            trace("scroll")
            if position.scrolled(), !isOpening, !resize.isResizing, table?.isHiddenOrHasHiddenAncestor == false {
                isScrolling = true
                ahead.scrolled()
            }
            guard position.isAtEnd, table?.window?.isKeyWindow == true, generation == transcript.generation else { return }
            onSeenEnd?(transcript.readOffset)
        }

        /// Of the table's rows; the tail's are always measured.
        private func isMeasured(_ row: Int) -> Bool {
            row >= transcript.rows.count || heights.measuredHeight(heights.key(transcript.rows[row])) != nil
        }

        /// The nearest row the scroll is heading for that isn't measured. None while the transcript has rows the table hasn't heard
        /// of, whose indexes are others, or while it bounces at an end, which looks like a scroll back.
        private func nextUnmeasured(within reach: Int) -> Int? {
            guard let table, generation == transcript.generation, pendingHeightRows.isEmpty, !resize.isResizing, !position.isPastAnEnd else { return nil }
            // Clamped at both ends: with a long tail the rows on screen can start past the transcript's last one.
            let visible = table.rows(in: table.visibleRect), rows = 0..<transcript.rows.count
            return position.goesUp ? (visible.lowerBound - reach..<visible.lowerBound).clamped(to: rows).last { !isMeasured($0) }
                : (visible.upperBound..<visible.upperBound + reach).clamped(to: rows).first { !isMeasured($0) }
        }

        private func measure(_ row: Int) {
            let r = transcript.rows[row]
            heights.measure(r, heights.key(r), at: resize.layoutWidth)
        }

        private func flushHeights() {
            guard let table, !pendingHeightRows.isEmpty else { return }
            let rows = pendingHeightRows.filteredIndexSet { $0 < transcript.rows.count }
            pendingHeightRows.removeAll()
            // What the user reads stays put: rows the table showed just above the screen (it prepares a little more
            // than what's visible) change height too, and moved everything below them. During a resize, where the
            // resize keeps it.
            let anchor = resize.anchor(changing: rows), bounces = position.isPastAnEnd
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: rows)
            }
            position.restore(anchor)
            if !bounces { position.stayInside() }
            trace("heights")
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            ScrollCounters.row { cell(of: row, in: tableView) }
        }

        private func cell(of row: Int, in tableView: NSTableView) -> NSView {
            let id = (row < transcript.rows.count ? builder.kind(of: transcript.rows[row]) : .tail).cell
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCell) ?? HostingCell(identifier: id)
            if row >= transcript.rows.count {
                guard row - transcript.rows.count < tail.count else { cell.set(EmptyView()); return cell }
                let t = tail[row - transcript.rows.count]
                cell.set(builder.tailCell(t))
                return cell
            }
            let r = transcript.rows[row]
            cell.set(builder.rowView(r))
            let k = heights.key(r)
            if heights.measuredHeight(k) == nil {
                // It was laid out with an estimate (or a height from another width): measure now and fix the height
                // after this pass.
                heights.measure(r, k, at: resize.layoutWidth)
                pendingHeightRows.insert(row)
                DispatchQueue.main.async { [weak self] in self?.flushHeights() }
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        /// An HTML visual reported its content height: re-measure that row without animation.
        private func visualHeightChanged(_ row: TranscriptRow, _ height: CGFloat) {
            guard abs((transcript.visualHeights[row.id] ?? 0) - height) > 1 else { return }
            transcript.visualHeights[row.id] = height
            heights.forget(row)
            guard let table, let index = transcript.rows.firstIndex(of: row) else { return }
            let pinned = position.isAtEnd
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            }
            if pinned { position.scrollToEnd() }
        }

        func toggle(_ row: TranscriptRow, animated: Bool = true, _ change: (TranscriptModel) -> Void) {
            change(transcript)
            heights.forget(row)
            guard let table, let index = transcript.rows.firstIndex(of: row) else { return }
            let indexes = IndexSet(integer: index)
            // Height changes run with the one spring, or instantly under Reduce Motion (layouts.md).
            if animated, let spring = builder.theme.spring.caAnimation(keyPath: "bounds", reduceMotion: reduceMotion) {
                // The cell on screen gets the new content in place, outside the animation. Reloading the row
                // inside it swapped in a new cell: the row faded out and back in above the expanding block.
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HostingCell {
                    cell.set(builder.rowView(row))
                    cell.layoutSubtreeIfNeeded()
                } else {
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = spring.settlingDuration
                    ctx.allowsImplicitAnimation = true
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            }
        }
    }
}
