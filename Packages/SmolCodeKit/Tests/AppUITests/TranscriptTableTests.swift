import AppCore
import AppKit
import Foundation
import Layouts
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

    private struct Shown {
        let window: NSWindow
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

    private func show(_ lines: [String], width: CGFloat, scrollers: NSScroller.Style, restDelay: Double = 0) async throws -> Shown {
        let url = FileManager.default.temporaryDirectory.appending(path: "table-\(UUID().uuidString).jsonl")
        try lines.joined().write(to: url, atomically: true, encoding: .utf8)
        let model = TranscriptModel(sessionID: SessionID("table"), fileURL: url)
        await model.refresh()
        return try show(model, width: width, scrollers: scrollers, restDelay: restDelay)
    }

    private func show(_ model: TranscriptModel, width: CGFloat, scrollers: NSScroller.Style, restDelay: Double) throws -> Shown {
        let coordinator = TranscriptTable.Coordinator(transcript: model)
        coordinator.restDelay = restDelay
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
        scroll.didTile = { [weak coordinator] in coordinator?.scrollViewDidTile() }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = scrollers
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        coordinator.table = table
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        window.contentView?.addSubview(scroll)
        coordinator.reload(scrollToEnd: true)
        window.layoutIfNeeded()
        return Shown(window: window, scroll: scroll, table: table, coordinator: coordinator)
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

    /// Lets the main queue run what was put off (heights noted after a layout pass) and lays out.
    private func settle(_ shown: Shown) async throws {
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(1))
            shown.window.layoutIfNeeded()
        }
    }

    /// Scrolls to the end and waits until every row is measured.
    private func measured(_ shown: Shown) async throws {
        try await settle(shown)
        shown.coordinator.scrollToEnd()
        let deadline = ContinuousClock.now + .seconds(20)
        while !shown.coordinator.isMeasured, ContinuousClock.now < deadline { try await settle(shown) }
        try #require(shown.coordinator.isMeasured)
    }

    /// Scrolls up and returns how far the row in the middle of the screen then is from where the scroll put it.
    private func stepUp(_ shown: Shown, by step: CGFloat) async throws -> CGFloat {
        let clip = shown.scroll.contentView, table = shown.table
        let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY))
        let before = table.rect(ofRow: row).minY - clip.bounds.minY
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - step))
        shown.scroll.reflectScrolledClipView(clip)
        try await settle(shown)
        return abs(table.rect(ofRow: row).minY - clip.bounds.minY - before - step)
    }

    /// Scrolling up onto rows never shown: they were laid out at an estimate and grew once shown. The row at the top kept
    /// its top in place, so everything below it, what the user was reading, was pushed down by hundreds of points.
    @Test func rowsShownWhileScrollingUpDontMoveWhatIsBelowThem() async throws {
        let shown = try await show(try longTranscript(turns: 60), width: 900, scrollers: .overlay, restDelay: 1_000)
        let clip = shown.scroll.contentView, table = shown.table
        try await settle(shown)
        shown.coordinator.scrollToEnd()
        try await settle(shown)
        try #require(clip.bounds.minY > 2_000)
        var worst: CGFloat = 0
        for _ in 0..<70 { worst = max(worst, try await stepUp(shown, by: 40)) }
        #expect(worst <= 1, "a row on screen jumped by \(worst) pt")
    }

    /// Every row is measured soon after the transcript opens, so the document has its real height and the scroller's
    /// knob neither shrinks nor moves off its place as rows are scrolled into view.
    @Test func theDocumentHasItsRealHeightBeforeItIsScrolled() async throws {
        let shown = try await show(try longTranscript(turns: 100), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        try await measured(shown)
        #expect(shown.coordinator.isAtEnd, "measuring the rows above moved the end")
        let height = table.frame.height
        while clip.bounds.minY > 0 {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY - 700, 0)))
            shown.scroll.reflectScrolledClipView(clip)
            try await settle(shown)
            #expect(abs(table.frame.height - height) <= 1)
        }
    }

    /// A turn running while the user reads further up: each new line reloads the table, which then guesses the heights
    /// of the rows it hasn't asked about again.
    @Test func scrollingUpAfterAReloadOfAVeryLongTranscriptDoesntJump() async throws {
        let shown = try await show(try longTranscript(turns: 250), width: 900, scrollers: .overlay)
        let clip = shown.scroll.contentView, table = shown.table
        try await measured(shown)
        let height = table.frame.height
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: (height * 0.6).rounded()))
        try await settle(shown)
        var worst: CGFloat = 0
        for step in 0..<30 {
            if step % 10 == 0 { shown.coordinator.reload(scrollToEnd: false) }
            worst = max(worst, try await stepUp(shown, by: 400))
        }
        #expect(worst <= 1, "a row on screen jumped by \(worst) pt")
    }

    /// Switching back to a Session makes its model and table anew: the heights measured before are used again.
    @Test func aTranscriptShownAgainKeepsItsMeasuredHeights() async throws {
        let first = try await show(try longTranscript(turns: 40), width: 900, scrollers: .overlay)
        try await measured(first)
        let model = TranscriptModel(sessionID: SessionID("table"), fileURL: first.coordinator.transcript.fileURL)
        await model.refresh()
        // Before anything is measured in the background, as if it had just been switched to.
        let again = try show(model, width: 900, scrollers: .overlay, restDelay: 1_000)
        try await settle(again)
        #expect(again.table.frame.height == first.table.frame.height)
    }
}
