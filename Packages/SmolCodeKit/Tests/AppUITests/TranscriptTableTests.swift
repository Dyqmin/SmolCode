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

    private func show(_ lines: [String], width: CGFloat, scrollers: NSScroller.Style) async throws -> Shown {
        let url = FileManager.default.temporaryDirectory.appending(path: "table-\(UUID().uuidString).jsonl")
        try lines.joined().write(to: url, atomically: true, encoding: .utf8)
        let model = TranscriptModel(sessionID: SessionID("table"), fileURL: url)
        await model.refresh()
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
}
