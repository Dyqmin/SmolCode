import AppKit
import Layouts
import ReadModel
import SwiftUI

/// How tall the transcript's rows are: measured, stale (measured at another width) or estimated, and the sizers that measure
/// them. It knows nothing of the table: when to measure which row, and when to tell the table, is the coordinator's.
@MainActor
final class TranscriptRowHeights {
    private let builder: TranscriptRowBuilder
    private var transcript: TranscriptModel { builder.transcript }

    /// What was measured of one transcript. It goes with it when the table shows another (`TranscriptModel.measured`).
    struct Known {
        /// The width the measured heights hold at.
        fileprivate(set) var width: CGFloat = 0
        /// Heights measured at `width`.
        fileprivate var measured: [RowKey: CGFloat] = [:]
        /// Heights measured at another width than the current one: estimates until each row is measured again, a few
        /// at a time, or when it's shown. Re-measuring every decoded row at once, when a resize
        /// ended or the column changed, froze the window for tens of milliseconds and more ("stale is not invalid").
        fileprivate var stale: [RowKey: CGFloat] = [:]
        /// A plain reply row's height without its text's: the same at every width, since everything else in it is one
        /// line (a collapsed thinking title, side chat markers, the files changed card, the action bar). A live
        /// resize sizes such a row from its text alone, with no SwiftUI measuring.
        fileprivate var replyOverheads: [RowKey: CGFloat] = [:]
        /// What they were measured with, besides their keys.
        var theme: Theme?
        var contentID = 0
        var pullRequestTitles = 0
    }
    var known = Known()
    var width: CGFloat { known.width }

    private let tailSizer = NSHostingController(rootView: AnyView(EmptyView()))
    /// One sizer per kind of row, each kept on its kind's views: measuring a prompt after a reply in one sizer
    /// rebuilt most of its graph.
    private var rowSizers: [TranscriptRowBuilder.RowKind: NSHostingController<AnyView>] = [:]

    init(builder: TranscriptRowBuilder) { self.builder = builder }

    /// The last rows are always measured for real (never estimated).
    nonisolated static let measuredTail = 8

    // MARK: What a height depends on

    /// What a row's height depends on, but for the width and the theme. A value, not a string: the table asks about every
    /// row when a resize starts, and building a string per row cost a long transcript milliseconds.
    struct RowKey: Hashable {
        fileprivate let id: ByteOffset, lines: Int, isLast: Bool, hidesBar: Bool, expanded: Bool, steps: Set<Int>, editing: Bool
        fileprivate let sideChats: String, changes: Int
    }

    func key(_ r: TranscriptRow) -> RowKey {
        // The line count is part of the key: a row only changes by gaining lines (the last row while it
        // streams in, a tool result arriving), so a reload keeps every other row's measured height. Being the
        // last row is too: only the last row of a reply shows its bar, so a tool run measured as the last row
        // (bar room) kept that room once the reply's text landed after it.
        RowKey(id: r.id, lines: r.offsets.count, isLast: transcript.rows.last?.id == r.id, hidesBar: builder.hidesBar(r),
               expanded: transcript.expanded.contains(r.id), steps: transcript.toggledSteps[r.id] ?? [],
               editing: transcript.editing == r.id, sideChats: builder.markers.signature(of: r.id),
               changes: transcript.turnChanges(for: r).count)
    }

    /// The width rows actually lay out at in a column: rows sit in the readable column (`readableColumn`: at most
    /// `readableWidth` plus 24 pt margins), so any column wider than that gives the same heights. Resizing a
    /// wide window then re-measures nothing.
    func layoutWidth(column: CGFloat) -> CGFloat { min(column.rounded(), builder.theme.readableWidth + 48) }

    /// The width a row's reply text is laid out at in a column `width` wide (`readableColumn`).
    private func textWidth(_ width: CGFloat) -> CGFloat { min(builder.theme.readableWidth, width - 2 * builder.theme.spacing.xl) }

    // MARK: Known heights

    func measuredHeight(_ k: RowKey) -> CGFloat? { known.measured[k] }
    func staleHeight(_ k: RowKey) -> CGFloat? { known.stale[k] }
    func takeStale(_ k: RowKey) -> CGFloat? { known.stale.removeValue(forKey: k) }

    /// The layout width changed: every height so far becomes an estimate.
    func invalidate(width: CGFloat) {
        known.stale.merge(known.measured) { _, measured in measured }
        known.measured.removeAll()
        known.width = width
    }

    /// What the row shows changed in a way its key doesn't tell.
    func forget(_ r: TranscriptRow) { known.measured.removeValue(forKey: key(r)) }

    /// Spacing and type may differ: nothing measured with the old theme holds.
    func removeAll() {
        known.measured.removeAll()
        known.stale.removeAll()
        known.replyOverheads.removeAll()
        changedFileLine = nil
    }

    /// Heights stay across changes: they're keyed by row and line count (`key`), so unchanged rows don't fall back to
    /// the estimate and jump (an edit or a rewind reloads the whole table).
    func trim(rowCount: Int) {
        let most = 4 * max(rowCount, 50)
        if known.measured.count > most { known.measured.removeAll() }
        if known.stale.count > most { known.stale.removeAll() }
    }

    // MARK: Measuring

    /// The row's height at `width`, kept: a reply's from its text and its overhead (no SwiftUI measuring), else its view's.
    @discardableResult
    func measure(_ r: TranscriptRow, _ k: RowKey, at width: CGFloat) -> CGFloat {
        ScrollCounters.count(\.measured)
        let h = ScrollCounters.timing(\.measure) { textHeight(r, k, at: width) ?? max(viewHeight(r, k, at: width), 1) }
        known.measured[k] = h
        known.stale[k] = nil
        return h
    }

    /// For a step of a live resize: a reply is measured from its text, laid out by its own text view (which then has no
    /// layout left to do at this width). Any other row's height is forgotten, so the table's question goes through the sizer.
    func measureTextOrForget(_ r: TranscriptRow, at width: CGFloat) {
        let k = key(r)
        known.measured[k] = textHeight(r, k, at: width)
    }

    /// A tail row's: never kept, its content changes as it streams in.
    func tailHeight(_ t: TailRow, at width: CGFloat) -> CGFloat {
        tailSizer.rootView = builder.tailView(t)
        return max(ceil(tailSizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height), 1)
    }

    private func textHeight(_ r: TranscriptRow, _ k: RowKey, at width: CGFloat) -> CGFloat? {
        guard let overhead = known.replyOverheads[k], let doc = replyText(r) else { return nil }
        return overhead + ReplyTextCache.heightInView(doc, width: textWidth(width))
    }

    /// Height of the row's SwiftUI view at the column width (wrapping included).
    private func viewHeight(_ r: TranscriptRow, _ k: RowKey, at width: CGFloat) -> CGFloat {
        let sizer = rowSizer(r)
        sizer.rootView = AnyView(builder.rowContent(r).environment(\.transcriptMeasuring, true))
        let h = ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        if let doc = replyText(r) { known.replyOverheads[k] = h - ReplyTextCache.height(doc, width: textWidth(width)) }
        return h
    }

    private func rowSizer(_ r: TranscriptRow) -> NSHostingController<AnyView> {
        let kind = builder.kind(of: r)
        if let s = rowSizers[kind] { return s }
        let s = NSHostingController(rootView: AnyView(EmptyView()))
        rowSizers[kind] = s
        return s
    }

    /// The text of a reply row sized by its text and a fixed overhead: not one with expanded thinking or
    /// unsupported blocks, whose other parts wrap.
    private func replyText(_ r: TranscriptRow) -> ReplyTextCache.Document? {
        guard ReplyRenderer.current == .appKit, transcript.isDecoded(r),
              case .assistant(let blocks, let thinking, let unsupported) = transcript.content(for: r), unsupported.isEmpty,
              thinking == nil || !transcript.expanded.contains(r.id) else { return nil }
        return ReplyTextCache.document(blocks, style: ReplyTextStyle(builder.theme), row: builder.replyRowKey(r))
    }

    // MARK: Estimates

    static let estimate: CGFloat = 36  // a collapsed tool run
    /// What a row's height is estimated from: what's around the text, a line, an empty line, the average width of a character.
    private struct Metrics { let base, line, empty, character: CGFloat }
    private static let prompt = Metrics(base: 82, line: 22, empty: 22, character: 7.6)
    private static let reply = Metrics(base: 0, line: 30, empty: 0, character: 6.5)
    private static let code = Metrics(base: 0, line: 17, empty: 17, character: 7.9)
    /// A card in a prompt without its lines, and each of them; the images above it.
    private static let card: CGFloat = 60, cardLine: CGFloat = 20, images: CGFloat = 100
    /// What a prompt's bubble leaves of the column: the room in front of it and its padding.
    private var bubbleInset: CGFloat { 72 + 2 * (builder.theme.spacing.ml + builder.theme.spacing.xxs) }

    /// A line of the card with the files a reply changed (`TurnChangesCard`), and the hairline under it: exact.
    private var changedFileLine: CGFloat?
    private func changedFiles(of r: TranscriptRow) -> CGFloat {
        let count = transcript.turnChanges(for: r).count
        guard count > 0 else { return 0 }
        let line = changedFileLine ?? ReplyTextBuilder.lineHeight(.reply(size: builder.theme.type.secondary)).rounded(.up) + 2 * builder.theme.spacing.m + 1
        changedFileLine = line
        return CGFloat(count) * line - 1 + builder.theme.spacing.s
    }

    /// Tests make estimates wrong with it: what's on screen stays put however wrong they are.
    var distort: (CGFloat) -> CGFloat = { $0 }

    func estimate(_ r: TranscriptRow, at width: CGFloat) -> CGFloat {
        // Whole points, like measured rows: every row starts on a pixel.
        distort((content(of: r, at: width) + changedFiles(of: r)).rounded())
    }

    /// A row's height before it's decoded: a prompt's or reply's from what it shows, which the outline counted, so the document
    /// hardly changes height, and the scroller's knob hardly moves, as rows are scrolled into view. Fitted on real Sessions
    /// (ADR 0189).
    private func content(of r: TranscriptRow, at width: CGFloat) -> CGFloat {
        switch r {
        case .assistantMessage(_, let offsets):
            var height = Self.reply.base
            for offset in offsets {
                if let shape = transcript.shape(at: offset) { height += Self.height(shape.text, Self.reply, width: textWidth(width)) }
            }
            return height
        case .prompt(_, let offset):
            guard let shape = transcript.shape(at: offset) else { return Self.prompt.base }
            let spacing = builder.theme.spacing, bubble = textWidth(width) - bubbleInset
            var height = Self.prompt.base + Self.height(shape.text, Self.prompt, width: bubble)
            height += Self.height(shape.code, Self.code, width: bubble - 2 * spacing.m)
            height += CGFloat(shape.codeCards) * 2 * spacing.m + CGFloat(shape.breaks) * spacing.s
            height += CGFloat(shape.cards) * Self.card + CGFloat(shape.cardLines) * Self.cardLine
            return height + (shape.hasImages ? Self.images : 0)
        default: return Self.estimate
        }
    }

    private static func height(_ text: TextShape, _ m: Metrics, width: CGFloat) -> CGFloat {
        CGFloat(text.lines(at: max(width, 1) / m.character)) * m.line + CGFloat(text.empty) * m.empty
    }
}
