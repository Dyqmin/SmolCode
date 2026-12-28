import AppKit
import ReadModel

/// Builds and caches reply text without a view (measuring it is in ReplyTextMeasuring.swift).
@MainActor
enum ReplyTextCache {
    final class Document {
        let text: NSAttributedString
        /// What the text was built from, for Copy (`ReplyClipboard`).
        let blocks: [MarkdownBlock]
        var heights: [CGFloat: CGFloat] = [:]
        /// The text view showing it, if any (`heightInView`).
        weak var view: ReplyNSTextView?
        /// Where its blocks start: the next text of a streaming reply is built on it (`ReplyTextBuilder.build`).
        let built: ReplyTextBuilder.Built
        /// A streaming reply's text: the text it was built on, and how much of its start is that text's, attributes and
        /// all. A storage holding that text keeps that much without comparing it (`replaceText`).
        weak var base: Document?
        var kept = 0
        init(_ built: ReplyTextBuilder.Built, blocks: [MarkdownBlock]) {
            self.text = built.text
            self.blocks = blocks
            self.built = built
        }

        /// How much of this text a storage holding `shown`'s keeps for sure.
        func kept(over shown: Document?) -> Int {
            guard let base, base === shown else { return 0 }
            return kept
        }
    }

    private final class Key: NSObject {
        let blocks: [MarkdownBlock]
        let style: ReplyTextStyle
        let hashValue_: Int
        init(_ blocks: [MarkdownBlock], _ style: ReplyTextStyle) {
            self.blocks = blocks
            self.style = style
            // Not every block: this runs on every lookup (each layout pass of every visible reply), and hashing a
            // long reply's whole tree cost more than the rest of a scroll. `isEqual` compares the blocks, so a
            // shared hash only costs a comparison (free when both arrays share storage, as a row's do).
            var h = Hasher()
            h.combine(blocks.count)
            h.combine(blocks.first)
            h.combine(blocks.last)
            h.combine(style)
            hashValue_ = h.finalize()
        }
        override var hash: Int { hashValue_ }
        override func isEqual(_ object: Any?) -> Bool {
            guard let o = object as? Key else { return false }
            return o.hashValue_ == hashValue_ && o.style == style && o.blocks == blocks
        }
    }

    private static let cache: NSCache<Key, Document> = {
        let c = NSCache<Key, Document>()
        c.countLimit = 400  // a few screens of replies in each open transcript
        return c
    }()

    static func document(_ blocks: [MarkdownBlock], style: ReplyTextStyle, streaming: Bool = false) -> Document {
        let key = Key(blocks, style)
        if let d = cache.object(forKey: key) { return d }
        let d = streaming ? continued(blocks, style: style) : Document(ReplyTextBuilder.build(blocks, style: style), blocks: blocks)
        cache.setObject(d, forKey: key)
        return d
    }

    /// The last streaming texts built, newest first, with their style.
    private static var streamed: [(doc: Document, style: ReplyTextStyle)] = []

    /// A streaming reply's text, built on the streamed text it continues from their last block that's the same on.
    /// Building all of it on every update made a long reply's updates cost more and more.
    private static func continued(_ blocks: [MarkdownBlock], style: ReplyTextStyle) -> Document {
        // How many blocks at the start are the same (`StreamingMarkdown` shares their storage: pointer checks).
        func same(_ other: [MarkdownBlock]) -> Int {
            var n = 0
            while n < min(blocks.count, other.count), blocks[n] == other[n] { n += 1 }
            return n
        }
        let base = streamed.filter { $0.style == style }.map { (doc: $0.doc, same: same($0.doc.blocks)) }.max { $0.same < $1.same }
        let d: Document
        if let base, base.same >= 2 {
            // Built again from the last block both have: its last paragraph changes with the block after it.
            let from = base.same - 1
            d = Document(ReplyTextBuilder.build(blocks, style: style, resuming: base.doc.built, from: from), blocks: blocks)
            d.base = base.doc
            d.kept = base.doc.built.starts[from]
        } else {
            d = Document(ReplyTextBuilder.build(blocks, style: style), blocks: blocks)
        }
        streamed.insert((d, style), at: 0)
        if streamed.count > 4 { streamed.removeLast() }
        return d
    }

    /// A transcript row's text by the row (`replyTextRow`): a row's lines never change while its file isn't replaced, so its
    /// Session, offset, line count and length name its text (`replyRowKey`). Found by the blocks instead, a row decoded again (the decoded-row cache holds 200, so a
    /// long Session scrolled through re-decodes) made every hit compare two equal copies paragraph by paragraph, a
    /// fifth of the main thread's time while scrolling.
    private final class RowKey: NSObject {
        let row: String
        let style: ReplyTextStyle
        init(_ row: String, _ style: ReplyTextStyle) { self.row = row; self.style = style }
        override var hash: Int { var h = Hasher(); h.combine(row); h.combine(style); return h.finalize() }
        override func isEqual(_ object: Any?) -> Bool {
            guard let o = object as? RowKey else { return false }
            return o.row == row && o.style == style
        }
    }

    private static let byRow: NSCache<RowKey, Document> = {
        let c = NSCache<RowKey, Document>()
        c.countLimit = 400
        return c
    }()

    /// A transcript's file was replaced: opened again it counts its rewrites from zero, and its rows may be named like the ones before.
    static func forgetRows() { byRow.removeAllObjects() }

    static func document(_ blocks: [MarkdownBlock], style: ReplyTextStyle, row: String?, streaming: Bool = false) -> Document {
        guard let row else { return document(blocks, style: style, streaming: streaming) }
        let key = RowKey(row, style)
        if let d = byRow.object(forKey: key) { return d }
        let d = document(blocks, style: style)
        byRow.setObject(d, forKey: key)
        return d
    }
}
