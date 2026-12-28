import AppKit
import Layouts
import ReadModel
import SwiftUI

/// A reply's Markdown as one selectable AppKit text (ADR 0082).
struct ReplyTextView: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    @Environment(\.theme) private var theme
    @Environment(\.replyTextRow) private var row
    @Environment(\.transcriptRow) private var transcriptRow
    @Environment(\.replyQuoteActions) private var quoteActions
    @Environment(\.replyStreams) private var streams
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// In the transcript's offscreen sizer only the size counts (from `ReplyTextCache`): the view is never drawn.
    @Environment(\.transcriptMeasuring) private var measuring

    private var document: ReplyTextCache.Document {
        ReplyTextCache.document(blocks, style: ReplyTextStyle(theme), row: row, streaming: streams)
    }

    final class Coordinator {
        weak var shown: ReplyTextCache.Document?
        /// The row the view shows, and that row's text (`replyTextRow`).
        var transcriptRow: ByteOffset?
        var row: String?
        var linkColor: NSColor?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ReplyNSTextView { ReplyNSTextView() }

    func updateNSView(_ view: ReplyNSTextView, context: Context) {
        // The sizer's view isn't drawn: filling it (the whole reply's text, glyphs and all) was wasted on every
        // measure, and as the document's view it would stand in for the one on screen (`heightInView`).
        guard !measuring else { return }
        view.quoteActions = quoteActions
        let style = ReplyTextStyle(theme)
        let doc = document
        let shown = context.coordinator.shown
        // Another row's reply, or this row's with more lines (what streamed in below landed in it): drawn for the first
        // time, like in a view of its own.
        let first = shown == nil || context.coordinator.row != row
        if context.coordinator.transcriptRow != transcriptRow { view.startRow() }
        context.coordinator.transcriptRow = transcriptRow
        context.coordinator.row = row
        guard shown !== doc else { return }
        context.coordinator.shown = doc
        view.replyLayout?.style = style
        view.document = doc
        doc.view = view
        // Only when they change: setting them redraws the whole view (all of a streaming reply, on every update).
        if context.coordinator.linkColor != style.linkColor {
            context.coordinator.linkColor = style.linkColor
            view.linkTextAttributes = [.foregroundColor: style.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        }
        if let storage = view.textStorage {
            let old = storage.length
            ReplyTextCache.replaceText(of: storage, with: doc.text, known: doc.kept(over: shown))
            view.textChanged(from: old, to: storage.length, first: first, streams: streams, animates: !reduceMotion,
                             spring: theme.spring, text: doc.text)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReplyNSTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? theme.readableWidth
        return CGSize(width: width, height: ReplyTextCache.height(document, width: width))
    }
}

extension EnvironmentValues {
    /// The transcript row a reply's text belongs to (Session, offset, line count), for `ReplyTextCache`; nil while
    /// it streams in.
    @Entry var replyTextRow: String? = nil
    /// The reply is streaming in: its new text fades in (ADR 0138).
    @Entry var replyStreams = false
    /// Quote and Ask in Side Chat in a reply's right-click menu (ADR 0110); none while it streams in.
    @Entry var replyQuoteActions = ReplyQuoteActions()
}

/// What a reply's right-click menu can do with the selection, besides Copy (ADR 0110).
struct ReplyQuoteActions {
    var quote: ((String) -> Void)? = nil
    var askInSideChat: ((String) -> Void)? = nil
    /// A link to a file (ADR 0141): true when it was opened, else the system opens the link.
    var openLink: ((URL) -> Bool)? = nil
    /// A link's file in the Session's folder, for its right-click menu; and an action on it.
    var linkedFile: ((URL) -> String?)? = nil
    var fileAction: ((String, FileMentionAction) -> Void)? = nil
    /// Runs a shell code block's command as a `!` command (ADR 0152). Nil where nothing can run.
    var runShell: ((String) -> Void)? = nil
}
