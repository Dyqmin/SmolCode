import AppCore
import AppKit
import Foundation
@testable import Layouts
import ReadModel
import SwiftUI
import Testing
@testable import AppUI

/// The transcript's table in a window, set up the way `TranscriptTable.makeNSView` sets it up.
@MainActor
struct TranscriptTableTests {
    private func line(_ type: String, _ uuid: String, parent: String?, _ text: String) throws -> String {
        let message: [String: Any] = type == "user"
            ? ["role": "user", "content": text]
            : ["id": "msg_\(uuid)", "role": "assistant", "content": [["type": "text", "text": text]]]
        let object: [String: Any] = ["parentUuid": parent ?? NSNull(), "isSidechain": false, "type": type, "uuid": uuid,
                                     "timestamp": "2026-12-15T09:00:00.000Z", "sessionId": "s", "message": message]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
    }

    /// A window that says it's in a live resize when told to: a real one needs a mouse.
    private final class ResizingWindow: NSWindow {
        var resizing = false
        override var inLiveResize: Bool { resizing }
        var pointerMoves = 0
        override func sendEvent(_ event: NSEvent) {
            if event.type == .mouseMoved { pointerMoves += 1 }
            super.sendEvent(event)
        }
    }

    private struct Shown {
        let window: ResizingWindow
        let scroll: TranscriptScrollView
        let table: NSTableView
        let coordinator: TranscriptTable.Coordinator

        /// The reply text views the table shows.
        var replies: [ReplyNSTextView] {
            func walk(_ view: NSView) -> [ReplyNSTextView] {
                (view as? ReplyNSTextView).map { [$0] } ?? view.subviews.flatMap(walk)
            }
            return walk(table)
        }
    }

    private func show(_ lines: [String], width: CGFloat, scrollers: NSScroller.Style) async throws -> Shown {
        let url = FileManager.default.temporaryDirectory.appending(path: "table-\(UUID().uuidString).jsonl")
        try lines.joined().write(to: url, atomically: true, encoding: .utf8)
        let model = TranscriptModel(sessionID: SessionID("table"), fileURL: url)
        await model.refresh()
        return try show(model, width: width, scrollers: scrollers)
    }

    private func show(_ model: TranscriptModel, width: CGFloat, scrollers: NSScroller.Style) throws -> Shown {
        let coordinator = TranscriptTable.Coordinator(transcript: model)
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = coordinator
        table.delegate = coordinator
        let scroll = TranscriptScrollView()
        scroll.didTile = { [weak coordinator] in coordinator?.resize.scrollViewDidTile() }
        scroll.didHide = { [weak coordinator] in coordinator?.scrollRested() }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = scrollers
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        coordinator.table = table
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(TranscriptTable.Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        let window = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        window.contentView?.addSubview(scroll)
        coordinator.reload(scrollToEnd: true)
        window.layoutIfNeeded()
        return Shown(window: window, scroll: scroll, table: table, coordinator: coordinator)
    }

    /// The file was replaced: a row at the same place may be another one, so its measured height doesn't hold.
    @Test func aRewriteMeasuresRowsAnew() async throws {
        let prompt = try line("user", "u1", parent: nil, "Go")
        let shown = try await show([prompt, try line("assistant", "a1", parent: "u1", "Short.")], width: 900, scrollers: .overlay)
        let model = shown.coordinator.transcript, rows = model.rows, before = shown.table.rect(ofRow: 1).height
        let long = (1...12).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        try (prompt + (try line("assistant", "a1", parent: "u1", long))).write(to: model.fileURL, atomically: true, encoding: .utf8)
        await model.refresh()
        try #require(model.rows == rows)
        shown.coordinator.rowsChanged(tail: [])
        shown.window.layoutIfNeeded()
        #expect(shown.table.rect(ofRow: 1).height > before + 200)
        #expect(shown.replies.last?.string.contains("Paragraph 12.") == true)
    }

    /// Replaced while it was closed, by a reply just as long: the row's text isn't taken from the one shown before.
    @Test func aTranscriptReplacedWhileClosedShowsItsOwnReplies() async throws {
        let prompt = try line("user", "u1", parent: nil, "Go")
        let first = try await show([prompt, try line("assistant", "a1", parent: "u1", "Alpha.")], width: 900, scrollers: .overlay)
        #expect(first.replies.last?.string.contains("Alpha.") == true)
        let old = first.coordinator.transcript
        try (prompt + (try line("assistant", "a1", parent: "u1", "Bravo."))).write(to: old.fileURL, atomically: true, encoding: .utf8)
        let again = TranscriptModel(sessionID: old.sessionID, fileURL: old.fileURL)
        await again.refresh()
        try #require(again.rows == old.rows)
        #expect(try show(again, width: 900, scrollers: .overlay).replies.last?.string.contains("Bravo.") == true)
    }

    // MARK: One table for one transcript after another

    private func model(_ name: String, _ lines: [String], places: ReadingPlaces? = nil) async throws -> TranscriptModel {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString).jsonl")
        try lines.joined().write(to: url, atomically: true, encoding: .utf8)
        let model = TranscriptModel(sessionID: SessionID(name), fileURL: url)
        model.places = places
        await model.refresh()
        return model
    }

    private func go(_ shown: Shown, to model: TranscriptModel) {
        shown.coordinator.leave()
        shown.coordinator.show(model, tail: [], pullRequestTitles: 0)
        shown.window.layoutIfNeeded()
    }

    /// The row at the top of the view and how far its top is from it.
    private func top(_ shown: Shown) -> (row: Int, y: CGFloat) {
        let row = shown.table.rows(in: shown.table.visibleRect).lowerBound
        return (row, shown.table.rect(ofRow: row).minY - shown.scroll.contentView.bounds.minY)
    }

    /// Rows at the same offsets in both: the cells must not keep the first one's text.
    @Test func theTableShowsTheNextTranscriptsRowsAtItsEnd() async throws {
        let a = try await model("a", [try line("user", "u1", parent: nil, "Go"), try line("assistant", "a1", parent: "u1", "Alpha.")])
        let b = try await model("b", [try line("user", "u1", parent: nil, "Go"), try line("assistant", "a1", parent: "u1", "Bravo.")])
        let shown = try show(a, width: 900, scrollers: .overlay)
        #expect(shown.replies.contains { $0.string.contains("Alpha.") })
        let view = try #require(shown.replies.first { $0.string.contains("Alpha.") })
        view.setSelectedRange(NSRange(location: 0, length: 3))
        go(shown, to: b)
        let onScreen = shown.replies.filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(onScreen.contains { $0.string.contains("Bravo.") })
        #expect(!onScreen.contains { $0.string.contains("Alpha.") })
        #expect(onScreen.allSatisfy { $0.selectedRange().length == 0 })
    }

    /// Back to where it was read, to the point, at once and once everything has settled; another left at its end opens there.
    @Test func aTranscriptComesBackWhereItWasLeft() async throws {
        let places = ReadingPlaces()
        let a = try await model("a", try longTranscript(turns: 60), places: places)
        let b = try await model("b", try longTranscript(turns: 50), places: places)
        let shown = try show(a, width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.scroll.contentView.scroll(to: NSPoint(x: shown.scroll.contentView.bounds.minX, y: shown.table.frame.height * 0.4))
        shown.scroll.reflectScrolledClipView(shown.scroll.contentView)
        try await settle(shown)
        let left = top(shown)
        go(shown, to: b)
        try await settle(shown)
        #expect(shown.coordinator.position.isAtEnd)
        go(shown, to: a)
        #expect(top(shown).row == left.row && abs(top(shown).y - left.y) < 1)
        #expect(!shown.coordinator.builder.hover.isScrolling)  // the app moved it, not the user
        try await settle(shown)
        #expect(top(shown).row == left.row && abs(top(shown).y - left.y) < 1)
        // Its model gone: read, decoded and measured anew, and still there.
        go(shown, to: b)
        let again = TranscriptModel(sessionID: a.sessionID, fileURL: a.fileURL)
        again.places = places
        go(shown, to: again)  // no rows yet
        #expect(shown.table.numberOfRows == 0)
        await again.refresh()
        shown.coordinator.rowsChanged(tail: [])
        shown.window.layoutIfNeeded()
        try await settle(shown)
        #expect(top(shown).row == left.row && abs(top(shown).y - left.y) < 1)
        // Left at the end again, it's forgotten.
        shown.coordinator.position.scrollToEnd()
        go(shown, to: b)
        #expect(places[a.sessionID] == nil)
    }

    /// A little above the end is a place too: the last rows can be under the composer. With new rows since, it goes on at the end, as
    /// it would have on screen.
    @Test func aTranscriptLeftNearItsEndComesBackThereUnlessItWentOn() async throws {
        let places = ReadingPlaces()
        let a = try await model("a", try longTranscript(turns: 20), places: places)
        let b = try await model("b", try longTranscript(turns: 10), places: places)
        let shown = try show(a, width: 900, scrollers: .overlay)
        shown.scroll.floating.bottom = 150
        try await settle(shown)
        let y = shown.coordinator.position.endOrigin - 80
        shown.scroll.contentView.scroll(to: NSPoint(x: shown.scroll.contentView.bounds.minX, y: y))
        try await settle(shown)
        try #require(shown.coordinator.position.isAtEnd)
        go(shown, to: b)
        go(shown, to: a)
        #expect(abs(shown.scroll.contentView.bounds.minY - y) < 1)
        go(shown, to: b)
        let file = try FileHandle(forWritingTo: a.fileURL)
        try file.seekToEnd()
        try file.write(contentsOf: Data(try line("user", "more", parent: a.rows.last.flatMap { a.lastUUID(of: $0) }, "More").utf8))
        try file.close()
        await a.refresh()
        go(shown, to: a)
        #expect(abs(shown.scroll.contentView.bounds.minY - shown.coordinator.position.endOrigin) <= 1)
    }

    /// Whether a prompt can be edited is asked in the background (Codex), and a visual reports its height when it likes: both can come after
    /// another Session is shown, whose row at the same offset must not hear of it.
    @Test func whatComesLateDoesNotReachTheNextTranscript() async throws {
        let a = try await model("a", try longTranscript(turns: 5)), b = try await model("b", try longTranscript(turns: 5))
        try #require(a.rows.map(\.id) == b.rows.map(\.id))
        let shown = try show(a, width: 900, scrollers: .overlay), builder = shown.coordinator.builder
        var open: (() -> Void)?
        builder.intents.canRewind = true
        builder.intents.startEdit = { _, answer in open = answer }
        var prefilled: [String] = []
        builder.onSendPrompt = { prefilled.append($0) }
        let prompt = try #require(a.rows.last { if case .prompt = $0 { true } else { false } })
        let view = builder.transcriptRow(prompt)
        let edit = try #require(view.actions?.edit)
        edit()
        let answer = try #require(open)
        go(shown, to: b)
        let before = shown.table.frame.height
        answer()
        view.onVisualHeight(700)
        view.toggle()
        view.toggleStep(0)
        view.actions?.cancelEdit()
        view.sendPrompt("Late")
        shown.window.layoutIfNeeded()
        #expect(b.editing == nil && b.editText.isEmpty && b.visualHeights.isEmpty && b.expanded.isEmpty && b.toggledSteps.isEmpty)
        #expect(a.editing == nil)  // the user went on: it doesn't open behind their back either
        #expect(shown.table.frame.height == before && prefilled.isEmpty)
        // Still there, or back: it opens.
        go(shown, to: a)
        answer()
        #expect(a.editing == prompt.id)
    }

    /// Another conversation at the same path, its rows at the same offsets: the place was the old one's.
    @Test(arguments: [true, false]) func aReplacedConversationOpensAtItsEnd(kept: Bool) async throws {
        let recent = RecentTranscripts()
        let a = try await model("a", try longTranscript(turns: 40), places: recent.places)
        let b = try await model("b", try longTranscript(turns: 10), places: recent.places)
        let shown = try show(a, width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.scroll.contentView.scroll(to: NSPoint(x: shown.scroll.contentView.bounds.minX, y: shown.table.frame.height * 0.4))
        try await settle(shown)
        go(shown, to: b)
        try #require(recent.places[a.sessionID] != nil)
        if kept { recent.keep(a) }
        let old = try String(contentsOf: a.fileURL, encoding: .utf8)
        try old.replacingOccurrences(of: "aragraph", with: "ARAGRAPH").write(to: a.fileURL, atomically: true, encoding: .utf8)
        #expect(recent.take(a.sessionID, file: a.fileURL) == nil)
        let other = TranscriptModel(sessionID: a.sessionID, fileURL: a.fileURL)
        other.places = recent.places
        await other.refresh()
        try #require(other.rows.map(\.id) == a.rows.map(\.id))
        go(shown, to: other)
        #expect(abs(shown.scroll.contentView.bounds.minY - shown.coordinator.position.endOrigin) <= 1)
    }

    /// Sessions whose rows are at the same offsets, and as long, in quick turn: whatever text the cells show is the Session's own.
    @Test func quickSwitchesShowOnlyTheSessionsOwnText() async throws {
        let names = ["ALFA", "BETA", "GAMA", "DELT", "ECHO"]
        var models: [TranscriptModel] = []
        for name in names {
            var lines: [String] = [], parent: String?
            for i in 0..<25 {
                lines.append(try line("user", "u\(i)", parent: parent, "\(name) asks \(i)"))
                lines.append(try line("assistant", "a\(i)", parent: "u\(i)", "\(name) answers \(i).\n\n\(name) again."))
                parent = "a\(i)"
            }
            models.append(try await model(name.lowercased(), lines, places: ReadingPlaces()))
        }
        try #require(Set(models.map { $0.rows.map(\.id) }).count == 1)
        let shown = try show(models[0], width: 900, scrollers: .overlay)
        var random = SystemRandomNumberGenerator()
        for turn in 1...60 {
            let i = (turn + Int.random(in: 0..<4, using: &random)) % names.count
            guard models[i] !== shown.coordinator.transcript else { continue }
            go(shown, to: models[i])
            if turn % 3 == 0 {
                shown.scroll.contentView.scroll(to: NSPoint(x: shown.scroll.contentView.bounds.minX, y: shown.table.frame.height * CGFloat.random(in: 0...0.8, using: &random)))
                shown.window.layoutIfNeeded()
            }
            let rows = shown.table.rows(in: shown.table.visibleRect)
            for row in rows.lowerBound..<rows.upperBound {
                let cell = try #require(shown.table.view(atColumn: 0, row: row, makeIfNecessary: false), "turn \(turn), row \(row)")
                let text = try #require(texts(cell, NSTextView.self).first?.string, "turn \(turn), row \(row)")
                let own = row % 2 == 0 ? "\(names[i]) asks \(row / 2)" : "\(names[i]) answers \(row / 2)."
                #expect(text.hasPrefix(own), "turn \(turn), row \(row): \(text)")
            }
        }
    }

    /// Passed by before its rows were read, a Session keeps the place it had.
    @Test func aTranscriptLeftBeforeItWasReadKeepsItsPlace() async throws {
        let places = ReadingPlaces()
        let b = try await model("b", try longTranscript(turns: 10), places: places)
        let shown = try show(b, width: 900, scrollers: .overlay)
        let empty = TranscriptModel(sessionID: SessionID("a"), fileURL: b.fileURL)
        empty.places = places
        let place = ReadingPlaces.Place(revision: try #require(b.revision), row: b.rows[3].id, offset: -10)
        places[empty.sessionID] = place
        go(shown, to: empty)
        go(shown, to: b)
        #expect(places[empty.sessionID] == place)
    }

    /// Kept while the file is the same conversation; read anew once it was replaced.
    @Test func recentTranscriptsAreKeptWhileTheirFileHolds() async throws {
        let recent = RecentTranscripts()
        let a = try await model("a", [try line("user", "u1", parent: nil, "Go"), try line("assistant", "a1", parent: "u1", "Alpha.")])
        a.outlines = recent.outlines
        recent.keep(a)
        #expect(recent.take(a.sessionID, file: a.fileURL) === a)
        recent.keep(a)
        let file = try FileHandle(forWritingTo: a.fileURL)
        try file.seekToEnd()
        try file.write(contentsOf: Data(try line("user", "u2", parent: "a1", "More").utf8))
        try file.close()
        #expect(recent.take(a.sessionID, file: a.fileURL) === a)  // it only grew
        await a.refresh()
        #expect(a.rows.count == 3)
        recent.keep(a)
        try (try line("user", "u1", parent: nil, "Other")).write(to: a.fileURL, atomically: true, encoding: .utf8)
        #expect(recent.take(a.sessionID, file: a.fileURL) == nil)
        // The oldest goes first, and leaves its outline.
        var models: [TranscriptModel] = []
        for i in 0...RecentTranscripts.limit {
            let m = try await model("m\(i)", [try line("user", "u1", parent: nil, "Go")])
            m.outlines = recent.outlines
            recent.keep(m)
            models.append(m)
        }
        #expect(!recent.holds(models[0]) && recent.holds(models[1]))
        #expect(recent.outlines.bytes > 0)
    }

    /// Opening the Files panel beside a wide Session narrows the transcript's scroll view. Inside its tile the table first
    /// takes the new frame less the old insets (here 776 − 630 = 146 pt) and then its readable column again. Measured at
    /// that width, a visible reply's text view was laid out at it and stayed wrapped there in its full-width view.
    /// With either scroller style: a legacy scroller (scroll bars always shown) takes its width from the clip view, and
    /// the column kept its readable width only with overlay scrollers. (macOS switches a process from overlay to legacy
    /// scrollers half a second after its first scroll view when a mouse is attached, so a full run saw both.)
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func aPanelOpeningBesideAWideTranscriptLeavesItsRepliesAtTheirWidth(scrollers: NSScroller.Style) async throws {
        let reply = (1...6).map { "Paragraph \($0) of a reply long enough to wrap onto more than one line in the readable column." }
            .joined(separator: "\n\n")
        let shown = try await show([try line("user", "u1", parent: nil, "Tell me about worktrees"),
                                    try line("assistant", "a1", parent: "u1", reply)], width: 1500,
                                   scrollers: scrollers)
        let theme = Theme.default
        let before = shown.replies
        try #require(!before.isEmpty)
        for view in before { #expect(view.bounds.width == theme.readableWidth) }

        shown.scroll.setFrameSize(NSSize(width: 870, height: 900))
        shown.window.layoutIfNeeded()

        let passedThrough = theme.readableWidth + 2 * theme.spacing.xl - (1500 - 870) - 2 * theme.spacing.xl
        for view in shown.replies {
            #expect(view.bounds.width == theme.readableWidth)
            #expect(view.textContainer?.size.width == view.bounds.width)
            #expect(view.document?.heights[passedThrough] == nil, "measured at the width the column only passed through")
        }
    }

    /// A transcript much longer than what the table prepares, with replies of very different heights.
    private func longTranscript(turns: Int) throws -> [String] {
        var lines: [String] = [], parent: String?
        for i in 0..<turns {
            lines.append(try line("user", "u\(i)", parent: parent, "Prompt \(i)"))
            let reply = (0...(i * 7 % 12)).map { "Paragraph \($0) of reply \(i), long enough to wrap onto more than one line in the readable column of the transcript." }
            lines.append(try line("assistant", "a\(i)", parent: "u\(i)", reply.joined(separator: "\n\n")))
            parent = "a\(i)"
        }
        return lines
    }

    /// Lets the main queue run what was put off (heights noted after a layout pass) and lays out, a frame of the display each time.
    private func settle(_ shown: Shown, passes: Int = 3) async throws {
        for _ in 0..<passes {
            await shown.coordinator.ahead.frame()
            try await Task.sleep(for: .milliseconds(1))
            shown.window.layoutIfNeeded()
        }
    }

    /// Scrolls up and returns how far a row that was on screen, and still is, then is from where the scroll put it.
    private func stepUp(_ shown: Shown, by step: CGFloat) async throws -> CGFloat {
        let clip = shown.scroll.contentView, table = shown.table
        // One that's still on screen after the step.
        let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY - step / 2))
        let before = table.rect(ofRow: row).minY - clip.bounds.minY
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - step))
        shown.scroll.reflectScrolledClipView(clip)
        try await settle(shown, passes: 8)  // a row that turns out shorter brings the next one on screen
        return abs(table.rect(ofRow: row).minY - clip.bounds.minY - before - step)
    }

    /// Scrolling up onto rows never shown: they were laid out at an estimate and grew once shown. The row at the top kept
    /// its top in place, so everything below it, what the user was reading, was pushed down by hundreds of points.
    @Test func rowsShownWhileScrollingUpDontMoveWhatIsBelowThem() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        try #require(clip.bounds.minY > 2_000)
        var worst: CGFloat = 0
        for _ in 0..<70 { worst = max(worst, try await stepUp(shown, by: 40)) }
        #expect(worst <= 1, "a row on screen jumped by \(worst) pt")
    }

    /// Replies never shown counted as one line, so the document kept growing under the scroller's knob while scrolling up.
    @Test func theDocumentHardlyChangesHeightAsRowsAreShown() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        let estimated = table.frame.height
        while clip.bounds.minY > 0 { _ = try await stepUp(shown, by: min(clip.bounds.minY, 700)) }
        // These paragraphs just wrap onto a second line: about the tallest text gets for its length.
        #expect(abs(table.frame.height - estimated) < table.frame.height / 3, "\(estimated) pt grew to \(table.frame.height) pt")
    }

    /// However wrong an estimate is, what's being read stays where it is: rows guessed at a hundredth or a hundred times their
    /// height, scrolled onto from either side, a line at a time and by most of a screen.
    @Test(arguments: [CGFloat(0.01), 0.3, 5, 100], [CGFloat(40), 700, -40, -700])
    func wildlyWrongEstimatesMoveNothingOnScreen(factor: CGFloat, step: CGFloat) async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, position = shown.coordinator.position
        shown.coordinator.heights.distort = { max(1, ($0 * factor).rounded()) }
        shown.coordinator.reload(scrollToEnd: true)
        try await settle(shown)
        position.scrollToEnd()
        try await settle(shown, passes: 8)
        if step < 0 {  // from the top down
            clip.scroll(to: .zero)
            shown.scroll.reflectScrolledClipView(clip)
            try await settle(shown, passes: 8)
        }
        var worst: CGFloat = 0, steps = 0
        while steps < 30, step > 0 ? clip.bounds.minY > step : clip.bounds.minY - step < position.endOrigin {
            worst = max(worst, try await stepUp(shown, by: step))
            steps += 1
        }
        try #require(steps > 3)
        #expect(shown.table.rows(in: shown.table.visibleRect).length > 0)
        #expect(worst <= 1, "a row on screen jumped by \(worst) pt in \(steps) steps")
    }

    /// The rows a scroll is about to show are measured before they come into view, and only those: not without a scroll, and no
    /// further than a few.
    @Test func onlyTheNextRowsOfAScrollAreMeasuredAhead() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table, heights = shown.coordinator.heights, rows = shown.coordinator.transcript.rows
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown, passes: 20)
        try #require(clip.bounds.minY > 2_000)
        func measured() -> [Int] { rows.indices.filter { heights.measuredHeight(heights.key(rows[$0])) != nil } }
        let before = measured()
        try await settle(shown, passes: 20)
        #expect(measured() == before)
        for _ in 0..<30 {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 2))
            shown.scroll.reflectScrolledClipView(clip)
            await shown.coordinator.ahead.frame(left: 1)
        }
        let new = Set(measured()).subtracting(before), first = table.rows(in: table.visibleRect).lowerBound
        #expect(!new.isEmpty && new.allSatisfy { (first - 8..<first + 8).contains($0) }, "\(new.sorted()) with \(first) at the top")
        #expect(new.contains(first - 1) || before.contains(first - 1))
    }

    /// How many rows are measured in a frame with plenty of time, after a scroll to `y` points below the end.
    private func measuredAhead(_ shown: Shown, scrolledTo y: CGFloat) async -> Int {
        let clip = shown.scroll.contentView, heights = shown.coordinator.heights, rows = shown.coordinator.transcript.rows
        func measured() -> Int { rows.count { heights.measuredHeight(heights.key($0)) != nil } }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: shown.coordinator.position.endOrigin + y))
        shown.scroll.reflectScrolledClipView(clip)
        let before = measured()
        await shown.coordinator.ahead.frame(left: 1)
        return measured() - before
    }

    /// Bouncing back from past the end goes up like a scroll: the rows above, measured then, moved the view AppKit was animating.
    @Test func aBounceMeasuresNothingAhead() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown, passes: 20)
        #expect(await measuredAhead(shown, scrolledTo: 60) == 0)
        #expect(await measuredAhead(shown, scrolledTo: 40) == 0)
        #expect(shown.coordinator.position.goesUp)
        #expect(await measuredAhead(shown, scrolledTo: -20) > 0)
    }

    /// With commands run since the last turn, the rows on screen can all be the tail's, far past the transcript's last one.
    @Test func aLongTailMeasuresTheTranscriptsRowsAhead() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.rowsChanged(tail: (0..<40).map { .prompt("Sent \($0)", images: [], waiting: $0) })
        shown.coordinator.position.scrollToEnd()
        try await settle(shown, passes: 20)
        let first = shown.table.rows(in: shown.table.visibleRect).lowerBound
        try #require(first > shown.coordinator.transcript.rows.count + 8)
        #expect(await measuredAhead(shown, scrolledTo: -10) == 0)
        #expect(shown.coordinator.position.goesUp)
    }

    /// Lines arrived and the table hasn't heard of them yet: the transcript's rows aren't the table's.
    @Test func rowsTheTableHasntHeardOfAreNotMeasuredAhead() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown, passes: 20)
        try await append([try line("user", "u60", parent: "a59", "Prompt 60")], to: shown)
        #expect(await measuredAhead(shown, scrolledTo: -10) == 0)
        shown.coordinator.rowsChanged(tail: [])
        #expect(await measuredAhead(shown, scrolledTo: -20) > 0)
    }

    /// A prompt never shown counted as three lines, however long: a pasted text of 18,000 pt took a quarter of the scroller's
    /// track with it when it was scrolled into view.
    @Test func aLongPromptHardlyChangesTheDocumentsHeightOnceShown() async throws {
        let pasted = (0..<400).map { $0 % 4 == 3 ? "" : "Line \($0) of a log someone pasted into the composer" }.joined(separator: "\n")
        var lines = try longTranscript(turns: 80)
        lines[60] = try line("user", "u30", parent: "a29", pasted)
        let shown = try await show(lines, width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        let estimated = table.frame.height
        let row = 60
        try #require(table.rect(ofRow: row).maxY < clip.bounds.minY)  // not on screen yet
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: table.rect(ofRow: row).minY))
        shown.scroll.reflectScrolledClipView(clip)
        try await settle(shown)
        #expect(table.rect(ofRow: row).height > 7_000)
        #expect(abs(table.frame.height - estimated) < 1_500, "\(estimated) pt grew to \(table.frame.height) pt")
    }

    /// The approval card floats over the transcript with the composer, so it comes as a larger bottom inset. The table is as
    /// tall as the room was when its rows don't fill it: scrolled to the table's end, the rows moved up under the header and
    /// left a gap above the card.
    @Test(arguments: [NSScroller.Style.overlay, .legacy])
    func anApprovalOverAShortTranscriptLeavesTheRowsWhereTheyAre(scrollers: NSScroller.Style) async throws {
        let shown = try await show([try line("user", "u1", parent: nil, "Run the tests"),
                                    try line("assistant", "a1", parent: "u1", "On it.")], width: 900, scrollers: scrollers)
        let clip = shown.scroll.contentView
        // As `TranscriptTable.updateNSView` does when the insets change.
        func float(_ bottom: CGFloat) async throws {
            let pinned = shown.coordinator.position.isAtEnd
            let height = shown.table.frame.height
            shown.scroll.floating = FloatingInsets(top: 40, bottom: bottom)
            // In the app the table keeps its height here (seen in a scroll trace); this window tiles it at once.
            shown.table.setFrameSize(NSSize(width: shown.table.frame.width, height: max(height, shown.table.frame.height)))
            if pinned { shown.coordinator.position.scrollToEnd() }
            #expect(clip.bounds.minY == -shown.scroll.contentInsets.top, "right after an inset of \(bottom)")
            try await settle(shown)
        }
        for (bottom, when) in [(CGFloat(120), "before the card"), (354, "with the card"), (120, "after it")] {
            try await float(bottom)
            #expect(clip.bounds.minY == -shown.scroll.contentInsets.top, "\(when)")
            #expect(shown.coordinator.position.isAtEnd, "\(when)")
        }
    }

    /// Rows that fit without the card but not above it: their end goes to just above the card.
    @Test func anApprovalOverRowsItWouldCoverScrollsOnlyTheirEndIntoView() async throws {
        let reply = (1...9).map { "Paragraph \($0)" }.joined(separator: "\n\n")
        let shown = try await show([try line("user", "u1", parent: nil, "Run the tests"),
                                    try line("assistant", "a1", parent: "u1", reply)], width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        shown.scroll.floating = FloatingInsets(top: 40, bottom: 120)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        let end = table.rect(ofRow: table.numberOfRows - 1).maxY
        let bottom = 900 - end  // the card's top is above the rows' end, by the top inset
        shown.scroll.floating = FloatingInsets(top: 40, bottom: bottom)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        #expect(abs(clip.bounds.maxY - shown.scroll.contentInsets.bottom - end) <= 1)
        #expect(shown.coordinator.position.isAtEnd)
    }

    /// Selecting text autoscrolls on a timer, wherever the pointer is. With the sidebar dragged to a fraction of a point the
    /// transcript started between two pixels, and each autoscroll moved it by that fraction: the rows crept left and
    /// jumped back while text was selected.
    @Test func selectingTextWithTheSidebarAtAFractionOfAPointMovesNothing() async throws {
        let shown = try await show(try longTranscript(turns: 20), width: 1218, scrollers: .overlay)
        let clip = shown.scroll.contentView
        let session = PanelFrames(width: 1218, sidebar: .init(open: true, width: 303.972), sides: []).session
        shown.scroll.frame = NSRect(x: session.x, y: 0, width: session.width, height: 900)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: (clip.bounds.minY - 500).rounded()))
        try await settle(shown)
        func drag(to point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDragged, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: shown.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let view = try #require(shown.replies.first), start = clip.bounds.origin
        for _ in 0..<60 {
            #expect(!view.autoscroll(with: try drag(to: NSPoint(x: session.x + 400, y: 450))))
            #expect(clip.bounds.origin == start)
        }
        // Past the bottom edge the transcript still follows the pointer, and only down.
        #expect(view.autoscroll(with: try drag(to: NSPoint(x: session.x + 400, y: -20))))
        #expect(clip.bounds.minY > start.y)
        #expect(clip.bounds.minX == start.x)
    }

    // MARK: Cells that show one row after another

    /// Scrolls through the whole transcript, a screen at a time, from the end to the start.
    private func scrollThrough(_ shown: Shown, _ each: () throws -> Void) async throws {
        let clip = shown.scroll.contentView
        while true {
            try each()
            guard clip.bounds.minY > 0 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY - 400, 0)))
            shown.scroll.reflectScrolledClipView(clip)
            try await settle(shown)
        }
    }

    private func texts<T: NSTextView>(_ view: NSView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { texts($0, type) }
    }

    /// Scrolling shows other rows in the same text views, each with its own text, laid out at its own height.
    @Test func cellsKeepTheirTextViewsFromRowToRow() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        var replies = Set<ObjectIdentifier>(), prompts = Set<ObjectIdentifier>(), seen = Set<Int>()
        try await scrollThrough(shown) {
            let rows = shown.table.rows(in: shown.table.visibleRect)
            for row in rows.lowerBound..<rows.upperBound {
                guard let cell = shown.table.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
                seen.insert(row)
                if row % 2 == 0 {
                    let text = try #require(texts(cell, PromptNSTextView.self).first)
                    #expect(text.string == "Prompt \(row / 2)")
                    prompts.insert(ObjectIdentifier(text))
                } else {
                    let text = try #require(texts(cell, ReplyNSTextView.self).first)
                    #expect(text.string.hasPrefix("Paragraph 0 of reply \(row / 2),"))
                    let used = try #require(text.layoutManager).usedRect(for: try #require(text.textContainer)).height
                    #expect(abs(text.frame.height - used) < 2, "row \(row): \(text.frame.height) pt for \(used) pt of text")
                    replies.insert(ObjectIdentifier(text))
                }
            }
        }
        #expect(Set(0..<120).subtracting(seen).sorted() == [])
        #expect(replies.count < 30, "\(replies.count) text views for 60 replies")
        #expect(prompts.count < 30, "\(prompts.count) text views for 60 prompts")
    }

    /// A selection is its row's: the next row in the cell has none.
    /// (Replies that start alike keep that part of the text view's storage, and equal ones all of it.)
    @Test func aCellShowingAnotherRowHasNoSelection() async throws {
        var lines: [String] = [], parent: String?
        for i in 0..<150 {
            lines.append(try line("user", "u\(i)", parent: parent, "Go on"))
            lines.append(try line("assistant", "a\(i)", parent: "u\(i)", i % 2 == 0 ? "Done." : "Done.\n\nThat was step \(i)."))
            parent = "a\(i)"
        }
        let shown = try await show(lines, width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        let clip = shown.scroll.contentView
        try #require(clip.bounds.minY > 5_000)
        var selected: [ObjectIdentifier: Int] = [:], reused = 0
        while clip.bounds.minY > 0 {
            for text in texts(shown.table, NSTextView.self) {
                let row = shown.table.row(for: text)
                if let before = selected[ObjectIdentifier(text)], before != row {
                    reused += 1
                    #expect(text.selectedRange().length == 0, "row \(before)'s selection in row \(row)")
                }
                text.setSelectedRange(NSRange(location: 0, length: 4))
                selected[ObjectIdentifier(text)] = row
            }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY - 2_500, 0)))
            shown.scroll.reflectScrolledClipView(clip)
            try await settle(shown)
        }
        #expect(reused > 20)
    }

    private struct Probe: View {
        final class Out { var hovering = false; var set: (Bool) -> Void = { _ in }; var owned = 0; var plain = 0 }
        let out: Out
        @RowHover private var hovering
        struct Counter: View {
            let read: (Int) -> Void
            @State private var id = Int.random(in: 1...Int.max)
            var body: some View { read(id); return Color.clear }
        }
        var body: some View {
            out.hovering = hovering
            out.set = { hovering = $0 }
            return VStack {
                Counter { out.owned = $0 }.ownedByRow()
                Counter { out.plain = $0 }
            }
        }
    }

    /// Hover ends with the row, and what's owned by a row is made again for the next one; the rest of the cell stays.
    @Test func aRowsStateEndsWithIt() async throws {
        let out = Probe.Out()
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        func show(_ row: ByteOffset) async throws {
            host.rootView = AnyView(Probe(out: out).environment(\.transcriptRow, ShownRow(content: 1, row: row)))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        try await show(1)
        out.set(true)
        try await show(1)
        #expect(out.hovering)
        let (owned, plain) = (out.owned, out.plain)
        try await show(2)
        #expect(!out.hovering)
        #expect(out.owned != owned)
        #expect(out.plain == plain)
    }

    // MARK: Action bars

    /// Replies scrolled by get no bar, only its room. One the pointer was over keeps its bar until its cell shows another row.
    @Test func aBarIsBuiltOnTheFirstHoverAndGoesWithItsRow() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        let table = shown.table, model = shown.coordinator.transcript, last = model.rows.count - 1
        /// SwiftUI gives each button a view for its focus ring.
        func buttons(_ view: NSView) -> Int { view.subviews.reduce("\(type(of: view))".contains("FocusRing") ? 1 : 0) { $0 + buttons($1) } }
        func cell(_ row: Int) -> NSView? { table.view(atColumn: 0, row: row, makeIfNecessary: false) }
        let hovered = try #require(cell(last))
        #expect(buttons(hovered) == 0)
        shown.coordinator.builder.hover.set(model.rows[last].id, true)
        try await settle(shown, passes: 20)
        #expect(buttons(hovered) == 2)
        shown.coordinator.builder.hover.set(model.rows[last].id, false)
        try await settle(shown, passes: 20)
        #expect(cell(last) === hovered && buttons(hovered) == 2, "the click that ended the hover still needs it")
        var reused = false
        try await scrollThrough(shown) {
            let rows = table.rows(in: table.visibleRect)
            for row in rows.lowerBound..<rows.upperBound where row % 2 == 1 && row != last {
                guard let cell = cell(row) else { continue }
                reused = reused || cell === hovered
                #expect(buttons(cell) == 0, "row \(row)")
            }
        }
        #expect(reused)
    }

    /// Rows slide by under a still pointer: what it's over shows its bar only once the scroll rests, and what shows one keeps it.
    @Test func barsWaitForTheScrollToRest() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        try await settle(shown)
        let hover = shown.coordinator.builder.hover, clip = shown.scroll.contentView
        hover.set(1, true)
        #expect(hover.contains(1))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 50))
        shown.scroll.reflectScrolledClipView(clip)
        hover.set(1, false)
        hover.set(2, true)
        hover.set(2, false)
        hover.set(3, true)
        #expect(hover.contains(1) && !hover.contains(2) && !hover.contains(3))
        await shown.coordinator.ahead.frame()
        #expect(!hover.contains(3))
        try await Task.sleep(for: .seconds(TranscriptRowsAhead.rest + 0.02))
        await shown.coordinator.ahead.frame()
        #expect(!hover.contains(1) && !hover.contains(2) && hover.contains(3))
    }

    /// The pointer keeps its look while rows slide by under it, and changes it again after, also when the transcript closes meanwhile.
    @Test func thePointerIsLeftAloneWhileScrolling() async throws {
        var shown: Shown? = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let window = try #require(shown?.window)
        try await settle(try #require(shown))
        func scroll() throws {
            let scroll = try #require(shown?.scroll), clip = scroll.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 50))
            scroll.reflectScrolledClipView(clip)
        }
        #expect(window.areCursorRectsEnabled)
        try scroll()
        try scroll()
        #expect(!window.areCursorRectsEnabled)
        try await Task.sleep(for: .seconds(TranscriptRowsAhead.rest + 0.02))
        await shown?.coordinator.ahead.frame()
        #expect(!window.areCursorRectsEnabled, "a frame with a scroll in it")
        try await Task.sleep(for: .seconds(TranscriptRowsAhead.rest + 0.02))
        await shown?.coordinator.ahead.frame()
        #expect(window.areCursorRectsEnabled)
        try scroll()
        shown?.scroll.isHidden = true  // under a maximized side pane: the scroll may go on, its clock doesn't
        #expect(window.areCursorRectsEnabled)
        try scroll()
        #expect(window.areCursorRectsEnabled)
        shown?.scroll.isHidden = false
        try scroll()
        #expect(!window.areCursorRectsEnabled)
        weak var coordinator = shown?.coordinator
        window.contentView = nil
        shown = nil
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator == nil && window.areCursorRectsEnabled)
    }

    /// The pointer is where the window is, but something else is in front there (this window isn't on screen at all).
    @Test func theLookUnderThePointerIsOnlyTheFrontWindows() {
        let at = NSEvent.mouseLocation
        let window = ResizingWindow(contentRect: NSRect(x: at.x - 100, y: at.y - 100, width: 200, height: 200), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.lookUnderPointer()
        #expect(window.pointerMoves == 0)
    }

    /// Hovering moves nothing: rows are as tall as they were measured before their bar is built, with it, and after.
    @Test func aRowKeepsItsHeightWhenItsBarIsBuilt() async throws {
        let lines = [try line("user", "u0", parent: nil, "Go"), try line("assistant", "a0", parent: "u0", "First."),
                     try tool("t0", parent: "a0", message: "msg_t0"), try line("assistant", "b0", parent: "t0", "Last.")]
        let shown = try await show(lines, width: 900, scrollers: .overlay)
        let c = shown.coordinator, rows = c.transcript.rows, width = c.heights.width
        try #require(rows.count == 4)
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        shown.window.contentView?.addSubview(host.view)
        func height(_ view: some View) async throws -> CGFloat {
            host.rootView = AnyView(view)
            for _ in 0..<2 {
                host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            return ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        for row in rows {
            let measured = c.heights.measure(row, c.heights.key(row), at: width)
            for group in [rows[0].id, rows[3].id] {  // the prompt, and the reply by its last row
                for hovered in [false, true, false] {
                    c.builder.hover.set(group, hovered)
                    #expect(try await height(c.builder.rowContent(row)) == measured, "row \(row.id), group \(group) hovered \(hovered)")
                }
            }
        }
    }

    /// Never built twice for a row, and built again for the cell's next one, also when that is hovered already.
    @Test func aBarIsItsRows() async throws {
        final class Out { var built = 0, there = 0 }
        struct Bar: View {
            let out: Out
            var body: some View {
                Color.clear.onAppear { out.built += 1; out.there += 1 }.onDisappear { out.there -= 1 }
            }
        }
        let out = Out()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host
        func show(_ row: ByteOffset, hovered: Bool) async throws {
            host.rootView = AnyView(HoverBar(bar: Bar(out: out), visible: hovered).environment(\.transcriptRow, ShownRow(content: 1, row: row)))
            for _ in 0..<2 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        for (row, hovered, built, there) in [(1, false, 0, 0), (1, true, 1, 1), (1, false, 1, 1), (1, true, 1, 1),
                                             (2, true, 2, 1), (2, false, 2, 1), (3, false, 2, 0)] as [(ByteOffset, Bool, Int, Int)] {
            try await show(row, hovered: hovered)
            #expect(out.built == built && out.there == there, "row \(row), hovered \(hovered): built \(out.built), there \(out.there)")
        }
    }

    /// A row's line is read for the time in its bar only once there is one.
    @Test func aRowsTimeIsReadForItsBar() async throws {
        var reads = 0
        let hover = HoverState(), actions = RowActions(kind: .reply(group: 5, showsBar: true), timestamp: { reads += 1; return .now }, copy: {}, fork: {})
        let host = NSHostingView(rootView: TranscriptRowView(row: .stopped(offset: 5), content: .stopped, expanded: false, openSteps: [], toggle: {},
                                                             toggleStep: { _ in }, actions: actions, hover: hover))
        host.layoutSubtreeIfNeeded()
        #expect(reads == 0)
        hover.set(5, true)
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        #expect(reads > 0)
    }

    // MARK: Changes at the end

    private func append(_ lines: [String], to shown: Shown) async throws {
        let file = try FileHandle(forWritingTo: shown.coordinator.transcript.fileURL)
        try file.seekToEnd()
        try file.write(contentsOf: Data(lines.joined().utf8))
        try file.close()
        await shown.coordinator.transcript.refresh()
    }

    private func tool(_ uuid: String, parent: String, message: String) throws -> String {
        let object: [String: Any] = ["parentUuid": parent, "isSidechain": false, "type": "assistant", "uuid": uuid, "timestamp": "2026-12-15T09:00:00.000Z",
                                     "sessionId": "s", "message": ["id": message, "role": "assistant", "content": [
                                        ["type": "tool_use", "id": "tu_\(uuid)", "name": "Bash", "input": ["command": "ls \(uuid)"]]]]]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
    }

    /// The table after the change is what a reload would have made: as many rows, each as tall as its content.
    private func expectSettled(_ shown: Shown, _ comment: Comment) {
        let table = shown.table, transcript = shown.coordinator.transcript
        #expect(table.numberOfRows == transcript.rows.count + shown.coordinator.tail.count, comment)
        table.enumerateAvailableRowViews { _, row in
            let had = table.rect(ofRow: row).height
            #expect(abs(had - shown.coordinator.tableView(table, heightOfRow: row)) < 0.5, comment)
        }
        for text in shown.replies {
            guard let layout = text.layoutManager, let container = text.textContainer else { continue }
            #expect(abs(text.frame.height - layout.usedRect(for: container).height) < 2, comment)
        }
    }

    /// Lines arriving at the end of a running turn: the cells on screen stay, the end stays in view, and the row that was
    /// the last one gives its bar's room back.
    @Test func newRowsAtTheEndKeepTheCellsOnScreen() async throws {
        let shown = try await show(try longTranscript(turns: 30), width: 900, scrollers: .overlay)
        let table = shown.table, c = shown.coordinator
        try await settle(shown)
        c.position.scrollToEnd()
        try await settle(shown)
        let last = c.transcript.rows.count - 1
        let cell = table.view(atColumn: 0, row: last, makeIfNecessary: false)
        try #require(cell != nil)
        let height = table.rect(ofRow: last).height

        try await append([try tool("t1", parent: "a29", message: "m1")], to: shown)
        c.rowsChanged(tail: [])
        try await settle(shown)
        #expect(table.view(atColumn: 0, row: last, makeIfNecessary: false) === cell)
        #expect(table.rect(ofRow: last).height < height)
        #expect(c.position.isAtEnd)
        expectSettled(shown, "a step group")

        // The group grows in place, then prose and a prompt follow, with a prompt being sent in the tail.
        let group = table.view(atColumn: 0, row: last + 1, makeIfNecessary: false)
        try await append([try tool("t2", parent: "t1", message: "m2")], to: shown)
        c.rowsChanged(tail: [.prompt("Next")])
        try await settle(shown)
        #expect(c.transcript.rows.count == last + 2)
        #expect(table.view(atColumn: 0, row: last + 1, makeIfNecessary: false) === group)
        expectSettled(shown, "a longer step group")

        try await append([try line("assistant", "z1", parent: "t2", "All done.\n\nTwo paragraphs."), try line("user", "z2", parent: "z1", "Next")], to: shown)
        c.rowsChanged(tail: [])
        try await settle(shown)
        #expect(c.transcript.rows.count == last + 4)
        #expect(shown.replies.contains { $0.string.hasPrefix("All done.") })
        #expect(c.position.isAtEnd)
        expectSettled(shown, "prose and a prompt")
    }

    /// Read further up while lines arrive: nothing on screen moves, and the document only grows by the new rows.
    @Test func newRowsAtTheEndMoveNothingFurtherUp() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay)
        let table = shown.table, clip = shown.scroll.contentView
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        for _ in 0..<10 { _ = try await stepUp(shown, by: 300) }
        let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY))
        let place = table.rect(ofRow: row).minY - clip.bounds.minY, before = table.rect(ofRow: row).minY
        var parent = "a59"
        for i in 0..<5 {
            try await append([try tool("n\(i)", parent: parent, message: "n\(i)"), try line("assistant", "p\(i)", parent: "n\(i)", "Then this.")], to: shown)
            parent = "p\(i)"
            shown.coordinator.rowsChanged(tail: [])
            #expect(abs(table.rect(ofRow: row).minY - clip.bounds.minY - place) <= 0.5)
            try await settle(shown)
            #expect(abs(table.rect(ofRow: row).minY - clip.bounds.minY - place) <= 0.5)
            #expect(table.rect(ofRow: row).minY == before, "the rows above keep the heights the table has")
        }
        expectSettled(shown, "after five changes")
    }

    // MARK: A live resize

    private func setWidth(_ width: CGFloat, of shown: Shown) {
        shown.scroll.setFrameSize(NSSize(width: width, height: 900))
        shown.window.layoutIfNeeded()
    }

    private func startResize(_ shown: Shown) {
        shown.window.resizing = true
        shown.coordinator.resize.liveResizeStarted(Notification(name: NSWindow.willStartLiveResizeNotification, object: shown.window))
    }

    private func endResize(_ shown: Shown) {
        shown.window.resizing = false
        shown.coordinator.resize.liveResizeEnded(Notification(name: NSWindow.didEndLiveResizeNotification, object: shown.window))
    }

    /// Dragging the window's edge while reading further up: the row at the top stays where it is, at every step and after
    /// the end, and the rows on screen have their height at the width they're shown at.
    @Test func aLiveResizeKeepsWhatIsReadInPlace() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 700, scrollers: .overlay)
        let table = shown.table, clip = shown.scroll.contentView
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        for _ in 0..<10 { _ = try await stepUp(shown, by: 300) }
        try #require(shown.scroll.contentView.bounds.minY > 1_000)
        let row = table.rows(in: table.visibleRect).lowerBound
        let place = table.rect(ofRow: row).minY - clip.bounds.minY
        func isInPlace(_ comment: Comment) {
            #expect(abs(table.rect(ofRow: row).minY - clip.bounds.minY - place) <= 1, comment)
        }
        startResize(shown)
        isInPlace("started")
        for width in stride(from: CGFloat(680), through: 440, by: -40) {
            setWidth(width, of: shown)
            isInPlace("at \(width) pt")
        }
        endResize(shown)
        isInPlace("ended")
        for _ in 0..<10 { try await settle(shown) }
        isInPlace("settled")
        expectSettled(shown, "after the resize")
    }

    /// A resize at the end stays at the end, and coming back to the width gives the document its height back.
    @Test func aLiveResizeAtTheEndStaysThere() async throws {
        let shown = try await show(try longTranscript(turns: 20), width: 700, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        startResize(shown)
        for width in [CGFloat(600), 500, 440, 560] {
            setWidth(width, of: shown)
            #expect(shown.coordinator.position.isAtEnd, "at \(width) pt")
        }
        endResize(shown)
        for _ in 0..<10 { try await settle(shown) }
        #expect(shown.coordinator.position.isAtEnd)
        expectSettled(shown, "after the resize")
    }

    // MARK: A reply streaming in

    private func message(_ paragraphs: Int) -> TailRow {
        let text = (0..<paragraphs).map { "Paragraph \($0) of a reply streaming in." }.joined(separator: "\n\n")
        return .message(InFlightMessage(id: "m", blocks: [0: .init(kind: "text", text: text)]))
    }

    /// A streaming reply grows in its cell, and the end stays in view.
    @Test func aStreamingReplyGrowsInItsCellAtTheEnd() async throws {
        let shown = try await show(try longTranscript(turns: 20), width: 900, scrollers: .overlay)
        let table = shown.table, c = shown.coordinator
        try await settle(shown)
        c.position.scrollToEnd()
        c.updateTail([message(1)])
        try await settle(shown)
        let row = c.transcript.rows.count
        #expect(table.numberOfRows == row + 1)
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
        try #require(cell != nil)
        var height = table.rect(ofRow: row).height
        for paragraphs in [3, 8, 60] {
            c.updateTail([message(paragraphs)])
            try await settle(shown)
            #expect(table.rect(ofRow: row).height > height)
            #expect(table.view(atColumn: 0, row: row, makeIfNecessary: false) === cell)
            #expect(c.position.isAtEnd)
            height = table.rect(ofRow: row).height
        }
        c.updateTail([])
        try await settle(shown)
        #expect(table.numberOfRows == row && c.position.isAtEnd)
        expectSettled(shown, "the reply is gone")
    }

    /// Read further up, a streaming reply moves nothing.
    @Test func aStreamingReplyMovesNothingFurtherUp() async throws {
        let shown = try await show(try longTranscript(turns: 40), width: 900, scrollers: .overlay)
        try await settle(shown)
        shown.coordinator.position.scrollToEnd()
        try await settle(shown)
        for _ in 0..<10 { _ = try await stepUp(shown, by: 300) }
        try #require(shown.scroll.contentView.bounds.minY > 1_000)
        let y = shown.scroll.contentView.bounds.minY
        for paragraphs in [1, 5, 30] {
            shown.coordinator.updateTail([message(paragraphs)])
            try await settle(shown)
            #expect(abs(shown.scroll.contentView.bounds.minY - y) <= 0.5)
        }
    }

    // MARK: Expanding

    /// A step group opens to its content's height and gives it back when closed.
    @Test func aStepGroupOpensAndCloses() async throws {
        let shown = try await show(try longTranscript(turns: 3) + [try tool("t1", parent: "a2", message: "m1"), try tool("t2", parent: "t1", message: "m2"),
                                                                   try line("assistant", "z1", parent: "t2", "All done.")],
                                   width: 900, scrollers: .overlay)
        let table = shown.table, c = shown.coordinator
        c.reduceMotion = true
        try await settle(shown)
        let index = c.transcript.rows.count - 2, row = c.transcript.rows[index]
        guard case .toolRun = row else { Issue.record("not a step group: \(row)"); return }
        let closed = table.rect(ofRow: index).height
        c.toggle(row) { $0.toggle(row) }
        try await settle(shown)
        #expect(table.rect(ofRow: index).height > closed)
        expectSettled(shown, "open")
        c.toggle(row) { $0.toggle(row) }
        try await settle(shown)
        #expect(table.rect(ofRow: index).height == closed)
        expectSettled(shown, "closed")
    }

    @Test func onlyAChangeOfTheEndIsOne() {
        typealias Change = TranscriptRowsUpdate
        func rows(_ n: Int) -> [TranscriptRow] { (0..<n).map { .stopped(offset: ByteOffset($0 * 10)) } }
        let old = rows(20)
        #expect(Change(from: old, to: old).map { [$0.same, $0.kept] } == [20, 20])
        #expect(Change(from: old, to: rows(23)).map { [$0.same, $0.kept] } == [20, 20])
        // The last row got more lines, and another follows.
        let grown: [TranscriptRow] = rows(19) + [.shell(offsets: [190, 195]), .stopped(offset: 200)]
        #expect(Change(from: old, to: grown).map { [$0.same, $0.kept] } == [19, 20])
        #expect(Change(from: old, to: rows(17)) == nil, "a rewind")
        #expect(Change(from: old, to: Array(rows(25).dropFirst())) == nil, "a change at the start")
        #expect(Change(from: old, to: rows(5) + [.stopped(offset: 900)]) == nil, "a branch")
        #expect(Change(from: [], to: old) == nil, "a first read")
    }

    /// What the table is told for a change of the end, and where the row the user reads is afterwards.
    @Test func aChangeOfTheEndSaysWhereItsRowsGo() throws {
        func rows(_ n: Int) -> [TranscriptRow] { (0..<n).map { .stopped(offset: ByteOffset($0 * 10)) } }
        let old: [TailRow] = [.prompt("Next"), .message(InFlightMessage(id: "m"))]
        // The pending prompt landed as a row, one more follows, and the reply streaming in is another tail row.
        let landed = try #require(TranscriptRowsUpdate(from: rows(20), tail: old, to: rows(22), tail: [old[1]]))
        #expect(landed.keptTail == 0)
        #expect(landed.removed == IndexSet(20..<22) && landed.added == IndexSet(20..<23))
        #expect(landed.changing == IndexSet(20..<22))

        // Only the tail's end goes.
        let gone = try #require(TranscriptRowsUpdate(from: rows(20), tail: old, to: rows(23), tail: [old[0]]))
        #expect(gone.keptTail == 1 && gone.keptTailRows == IndexSet(integer: 23))
        #expect(gone.removed == IndexSet(integer: 21) && gone.added == IndexSet(20..<23))
        #expect(gone.index(after: 5) == 5)
        #expect(gone.index(after: 20) == 23, "the kept tail row moved down by the new rows")

        // A row that another one now comes before.
        let pushed: [TranscriptRow] = rows(19) + [.stopped(offset: 185), .stopped(offset: 190)]
        let update = try #require(TranscriptRowsUpdate(from: rows(20), to: pushed))
        #expect(update.kept == 19 && update.index(after: 19) == 20)
        #expect(update.removed == IndexSet(integer: 19) && update.added == IndexSet(19..<21))
    }
}
