import AppKit
import Layouts
import SwiftUI

/// Which view draws a reply's Markdown. AppKit text (the default) is one selectable text per reply, so a
/// selection runs across paragraphs, lists, code and tables (ADR 0082). SwiftUI is the earlier renderer, kept
/// for comparison: `-replyRenderer swiftUI` at launch.
enum ReplyRenderer: String, Sendable {
    case appKit, swiftUI

    static let current: ReplyRenderer = UserDefaults.standard.string(forKey: "replyRenderer").flatMap(Self.init) ?? .appKit
}

/// The values a reply's look depends on, all from the `Theme` (and the cache key for the built text).
struct ReplyTextStyle: Hashable, Sendable {
    var prose: CGFloat
    var lineSpacing: CGFloat
    var blockSpacing: CGFloat
    var code: CGFloat
    var secondarySize: CGFloat
    /// Inside padding of code cards and tables (`spacing.m`).
    var cardPadding: CGFloat
    /// Gap between a list marker and its text, above a heading, under a code label (`spacing.s`).
    var gap: CGFloat
    /// Cell padding and inline chip padding (`spacing.xs`).
    var tight: CGFloat
    /// One nesting step of a list, and a quote's indent (`spacing.ml`).
    var indentStep: CGFloat
    /// Card corners (`radius.medium`) and inline chip corners (3.5, `InlineCodeRenderer`).
    var cardRadius: CGFloat
    var chipRadius: CGFloat
    var ink: Bool
    var body: String
    var heading: String
    var link: String

    init(_ theme: Theme) {
        prose = theme.type.prose
        lineSpacing = theme.type.proseLineSpacing
        blockSpacing = theme.type.blockSpacing
        code = theme.type.code
        secondarySize = theme.type.secondary
        cardPadding = theme.spacing.m
        gap = theme.spacing.s
        tight = theme.spacing.xs
        indentStep = theme.spacing.ml
        cardRadius = theme.radius.medium
        chipRadius = InlineCodeRenderer.radius
        ink = theme.surface == .ink
        body = theme.palette.body
        heading = theme.palette.heading
        link = theme.palette.link
    }

    var bodyColor: NSColor { ink ? NSColor(hex: body) : .labelColor }
    var headingColor: NSColor { ink ? NSColor(hex: heading) : .labelColor }
    var secondaryColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.6) : .secondaryLabelColor }
    var tertiaryColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.38) : .tertiaryLabelColor }
    var linkColor: NSColor { ink ? NSColor(hex: link) : .linkColor }
    /// A wash: primary at a low opacity (visual-design.md, "Wash").
    func wash(_ opacity: CGFloat) -> NSColor { (ink ? NSColor.white : NSColor.black).withAlphaComponent(opacity) }
}

extension NSAttributedString.Key {
    /// A code block: a card behind its lines. Value: the fence language, "" for none (drawn as a label).
    static let replyCodeBlock = NSAttributedString.Key("smolcode.replyCodeBlock")
    /// An inline `code` span: a chip behind it.
    static let replyInlineCode = NSAttributedString.Key("smolcode.replyInlineCode")
    /// A block quote: a bar on its leading edge.
    static let replyQuote = NSAttributedString.Key("smolcode.replyQuote")
    /// A thematic break: a hairline across the column.
    static let replyRule = NSAttributedString.Key("smolcode.replyRule")
    /// A table: a card behind its cells.
    static let replyTable = NSAttributedString.Key("smolcode.replyTable")
}

/// Markdown blocks as one `NSAttributedString` in the transcript's look (visual-design.md), with the SwiftUI
/// renderer's sizes and spacing tokens. Cards, chips, bars and rules are attributes drawn by
/// `ReplyLayoutManager`: everything that reads as text is selectable text, and nothing else is.
enum ReplyTextBuilder {
    static func attributed(_ blocks: [MarkdownBlock], style s: ReplyTextStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: s.prose)

        func paragraph(indent: CGFloat = 0, head: CGFloat? = nil, before: CGFloat = 0, tab: CGFloat? = nil) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = indent
            p.headIndent = head ?? indent
            p.lineSpacing = s.lineSpacing
            p.paragraphSpacingBefore = before
            // AppKit adds the line spacing under a paragraph's last line too; SwiftUI's gap doesn't include it.
            p.paragraphSpacing = s.blockSpacing - s.lineSpacing
            p.tabStops = tab.map { [NSTextTab(textAlignment: .left, location: $0)] } ?? []
            return p
        }
        /// The gap below a table: its cells carry no paragraph spacing (it would grow the cells), so the next
        /// block starts lower by this much.
        var pendingSpace: CGFloat = 0
        /// Appends one block as its own paragraph(s). With `style` the block gets it; without, the block keeps
        /// the paragraph styles it carries (code: one style per line).
        func append(_ text: NSAttributedString, _ style: NSParagraphStyle?) {
            if out.length > 0 {
                // The separating newline ends the previous paragraph: it takes that paragraph's style (and
                // card), but not a chip or link that happened to end it.
                var prev = out.attributes(at: out.length - 1, effectiveRange: nil)
                prev[.replyInlineCode] = nil
                prev[.link] = nil
                out.append(NSAttributedString(string: "\n", attributes: prev))
            }
            let start = out.length
            out.append(text)
            if let style { out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start)) }
            if pendingSpace > 0, start < out.length {
                var first = NSRange()
                if let p = (out.attribute(.paragraphStyle, at: start, effectiveRange: &first) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    p.paragraphSpacingBefore += pendingSpace
                    out.addAttribute(.paragraphStyle, value: p, range: NSIntersectionRange(first, NSRange(location: start, length: out.length - start)))
                }
            }
            pendingSpace = 0
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .paragraph(let text):
                append(inline(text, font: body, color: s.bodyColor), paragraph())
            case .heading(let level, let text):
                let font = NSFont.systemFont(ofSize: s.prose + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold)
                append(inline(text, font: font, color: s.headingColor), paragraph(before: index == 0 ? 0 : s.gap))
            case .listItem(let depth, let marker, let text):
                let markerFont = NSFont.monospacedDigitSystemFont(ofSize: s.prose, weight: .regular)
                let indent = CGFloat(depth) * s.indentStep
                let head = indent + ceil((marker as NSString).size(withAttributes: [.font: markerFont]).width) + s.gap
                let line = NSMutableAttributedString(string: marker + "\t", attributes: [.font: markerFont, .foregroundColor: s.secondaryColor])
                line.append(inline(text, font: body, color: s.bodyColor))
                append(line, paragraph(indent: indent, head: head, tab: head))
            case .quote(let text):
                let line = NSMutableAttributedString(attributedString: inline(text, font: body, color: s.secondaryColor))
                line.addAttribute(.replyQuote, value: true, range: NSRange(location: 0, length: line.length))
                append(line, paragraph(indent: s.cardPadding))
            case .rule:
                append(NSAttributedString(string: "\u{200B}", attributes: [.font: body, .foregroundColor: s.bodyColor, .replyRule: true]), paragraph())
            case .code(let language, let code, let highlighted):
                append(codeBlock(code, language: language, highlighted: highlighted, style: s), nil)
            case .table(let header, let rows):
                if let table = table(header: header, rows: rows, style: s) {
                    append(table, nil)
                    pendingSpace = s.blockSpacing
                }
            }
        }
        // No gap below the reply's last block; code keeps its card's bottom padding.
        var range = NSRange()
        if out.length > 0, let p = out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: &range) as? NSParagraphStyle {
            let last = p.mutableCopy() as! NSMutableParagraphStyle
            last.paragraphSpacing = out.attribute(.replyCodeBlock, at: out.length - 1, effectiveRange: nil) == nil ? 0 : s.cardPadding
            out.addAttribute(.paragraphStyle, value: last, range: range)
        }
        return out
    }

    /// The label above code, drawn inside the card (not text, so it isn't copied with the code).
    static func labelFont(_ s: ReplyTextStyle) -> NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .medium) }

    /// Code: one paragraph per line, highlighted with the transcript's palette; the first line has room above
    /// for the card's padding and label, the last room below for padding and the block gap.
    private static func codeBlock(_ code: String, language: String?, highlighted: AttributedString?, style s: ReplyTextStyle) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: s.code, weight: .regular)
        let text = NSMutableAttributedString(string: code.isEmpty ? " " : code, attributes: [.font: font, .foregroundColor: s.bodyColor])
        // The colors `MarkdownBlocks.parse` already worked out (tree-sitter runs once per block).
        if let highlighted, String(highlighted.characters) == code {
            var location = 0
            for (color, range) in highlighted.runs[\.foregroundColor] {
                let length = highlighted[range].characters.reduce(0) { $0 + $1.utf16.count }
                if let color { text.addAttribute(.foregroundColor, value: NSColor(color), range: NSRange(location: location, length: length)) }
                location += length
            }
        }
        let label = (language ?? "").trimmingCharacters(in: .whitespaces)
        text.addAttribute(.replyCodeBlock, value: label, range: NSRange(location: 0, length: text.length))
        let top = s.cardPadding + (label.isEmpty ? 0 : ceil(labelFont(s).boundingRectForFont.height) + s.gap)
        let ns = text.string as NSString
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, _, enclosing, _ in
            lines.append(enclosing)
        }
        for (i, range) in lines.enumerated() {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = s.cardPadding
            p.headIndent = s.cardPadding
            p.tailIndent = -s.cardPadding
            p.lineSpacing = 3  // the SwiftUI code block's line spacing
            p.paragraphSpacingBefore = i == 0 ? top : 0
            p.paragraphSpacing = i == lines.count - 1 ? s.cardPadding + s.blockSpacing : 0
            text.addAttribute(.paragraphStyle, value: p, range: range)
        }
        return text
    }

    /// A table as `NSTextTable` cells: header semibold with a hairline under it, a card behind it all.
    private static func table(header: [AttributedString], rows: [[AttributedString]], style s: ReplyTextStyle) -> NSAttributedString? {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return nil }
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        let font = NSFont.systemFont(ofSize: s.secondarySize)
        let bold = NSFont.systemFont(ofSize: s.secondarySize, weight: .semibold)
        let out = NSMutableAttributedString()
        let lastRow = rows.count
        for (r, cells) in ([header] + rows).enumerated() {
            for c in 0..<columns {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                // Cells on the card's edge carry its padding: a table's own padding isn't applied.
                block.setWidth(c == 0 ? s.cardPadding : s.gap, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(c == columns - 1 ? s.cardPadding : s.gap, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(r == 0 ? s.cardPadding : s.tight, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(r == lastRow ? s.cardPadding : s.tight, type: .absoluteValueType, for: .padding, edge: .maxY)
                if r == 0 {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    block.setBorderColor(s.tertiaryColor, for: .maxY)
                }
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                let text = cells.indices.contains(c) ? cells[c] : AttributedString()
                let cell = NSMutableAttributedString(attributedString: inline(text, font: r == 0 ? bold : font, color: s.bodyColor))
                if !(r == rows.count && c == columns - 1) { cell.append(NSAttributedString(string: "\n")) }
                cell.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: cell.length))
                out.append(cell)
            }
        }
        out.addAttribute(.replyTable, value: true, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Inline runs: bold, italic, code (a chip, with a thin space each side), links, strikethrough.
    static func inline(_ s: AttributedString, font: NSFont, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in s.runs {
            let text = String(s[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            let code = intent.contains(.code)
            if code {
                // Monospaced at the surrounding size (ADR 0066); bold stays for **`code`**.
                f = NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: traits.contains(.bold) ? .bold : .regular)
                traits.remove(.bold)
                attrs[.replyInlineCode] = true
            }
            if !traits.isEmpty {
                f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)), size: f.pointSize) ?? f
            }
            attrs[.font] = f
            if let link = run.link { attrs[.link] = link }
            if run.strikethroughStyle != nil { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let thin = NSAttributedString(string: "\u{2009}", attributes: [.font: font, .foregroundColor: color])
            if code { out.append(thin) }
            out.append(NSAttributedString(string: text, attributes: attrs))
            if code { out.append(thin) }
        }
        return out
    }
}

/// Draws what the attributes mark, under the glyphs: code and table cards, inline chips, quote bars, rules.
final class ReplyLayoutManager: NSLayoutManager {
    var style: ReplyTextStyle?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let style, let storage = textStorage, let container = textContainers.first else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let width = container.size.width

        storage.enumerateAttribute(.replyCodeBlock, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let label = value as? String, NSIntersectionRange(range, chars).length > 0 || NSLocationInRange(chars.location, range) else { return }
            let rect = blockRect(range, width: width, origin: origin, extraTop: style.cardPadding + labelRoom(label, style),
                                 extraBottom: style.cardPadding)
            style.wash(0.05).setFill()
            NSBezierPath(roundedRect: rect, xRadius: style.cardRadius, yRadius: style.cardRadius).fill()
            if !label.isEmpty {
                NSAttributedString(string: label, attributes: [.font: ReplyTextBuilder.labelFont(style), .foregroundColor: style.tertiaryColor])
                    .draw(at: NSPoint(x: rect.minX + style.cardPadding, y: rect.minY + style.cardPadding))
            }
        }
        storage.enumerateAttribute(.replyTable, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil, NSIntersectionRange(range, chars).length > 0 || NSLocationInRange(chars.location, range) else { return }
            let rect = tableCard(range, style: style, width: width).offsetBy(dx: origin.x, dy: origin.y)
            style.wash(0.04).setFill()
            NSBezierPath(roundedRect: rect, xRadius: style.cardRadius, yRadius: style.cardRadius).fill()
        }
        storage.enumerateAttribute(.replyQuote, in: chars) { value, range, _ in
            guard value != nil else { return }
            let rect = blockRect(range, width: width, origin: origin, extraTop: 0, extraBottom: 0)
            style.wash(0.18).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height).fill()  // the SwiftUI quote bar's width
        }
        storage.enumerateAttribute(.replyRule, in: chars) { value, range, _ in
            guard value != nil else { return }
            let rect = blockRect(range, width: width, origin: origin, extraTop: 0, extraBottom: 0)
            style.tertiaryColor.setFill()
            NSRect(x: rect.minX, y: rect.midY.rounded(), width: rect.width, height: 1).fill()
        }
        storage.enumerateAttribute(.replyInlineCode, in: chars) { value, range, _ in
            guard value != nil, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            style.wash(0.1).setFill()
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            // One chip per line the span is on: tight horizontally (the selection's rects), and from the
            // font's ascender to its descender around the baseline, not the line's extra spacing.
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                    in: container) { rect, _ in
                let lineGlyph = self.glyphIndex(for: NSPoint(x: rect.minX + 1, y: rect.midY), in: container)
                let fragment = self.lineFragmentRect(forGlyphAt: lineGlyph, effectiveRange: nil)
                let baseline = fragment.minY + self.location(forGlyphAt: lineGlyph).y
                let chip = NSRect(x: rect.minX - InlineCodeRenderer.padding.width, y: baseline - font.ascender - InlineCodeRenderer.padding.height,
                                  width: rect.width + 2 * InlineCodeRenderer.padding.width,
                                  height: font.ascender - font.descender + 2 * InlineCodeRenderer.padding.height)
                NSBezierPath(roundedRect: chip.offsetBy(dx: origin.x, dy: origin.y), xRadius: style.chipRadius, yRadius: style.chipRadius).fill()
            }
        }
    }

    /// A table's card: its cells' line fragments plus the padding the edge cells carry, full width.
    /// (`boundsRect(for:glyphRange:)` returns zero until a view has drawn the table.)
    func tableCard(_ chars: NSRange, style: ReplyTextStyle, width: CGFloat) -> NSRect {
        let glyphs = glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            top = min(top, rect.minY)
            bottom = max(bottom, rect.maxY)
        }
        guard top <= bottom else { return .zero }
        return NSRect(x: 0, y: top - style.cardPadding, width: width, height: bottom - top + 2 * style.cardPadding)
    }

    private func labelRoom(_ label: String, _ s: ReplyTextStyle) -> CGFloat {
        label.isEmpty ? 0 : ceil(ReplyTextBuilder.labelFont(s).boundingRectForFont.height) + s.gap
    }

    /// The rect a block's lines take, full container width, grown by the card's padding above and below.
    private func blockRect(_ chars: NSRange, width: CGFloat, origin: NSPoint, extraTop: CGFloat, extraBottom: CGFloat) -> NSRect {
        let glyphs = glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            top = min(top, used.minY)
            bottom = max(bottom, used.maxY)
        }
        guard top <= bottom else { return .zero }
        return NSRect(x: origin.x, y: origin.y + top - extraTop, width: width, height: bottom - top + extraTop + extraBottom)
    }
}

/// Builds, caches and measures reply text without a view: row heights in the transcript come from here, so
/// measuring a row never creates an `NSTextView`.
@MainActor
enum ReplyTextCache {
    final class Document {
        let text: NSAttributedString
        var heights: [CGFloat: CGFloat] = [:]
        init(_ text: NSAttributedString) { self.text = text }
    }

    private final class Key: NSObject {
        let blocks: [MarkdownBlock]
        let style: ReplyTextStyle
        let hashValue_: Int
        init(_ blocks: [MarkdownBlock], _ style: ReplyTextStyle) {
            self.blocks = blocks
            self.style = style
            var h = Hasher()
            h.combine(blocks)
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

    static func document(_ blocks: [MarkdownBlock], style: ReplyTextStyle) -> Document {
        let key = Key(blocks, style)
        if let d = cache.object(forKey: key) { return d }
        let d = Document(ReplyTextBuilder.attributed(blocks, style: style))
        cache.setObject(d, forKey: key)
        return d
    }

    private static let storage = NSTextStorage()
    private static let layout: ReplyLayoutManager = {
        let l = ReplyLayoutManager()
        storage.addLayoutManager(l)
        let c = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        c.lineFragmentPadding = 0
        l.addTextContainer(c)
        return l
    }()

    /// The text's height at `width`, as `ReplyNSTextView` lays it out.
    static func height(_ doc: Document, width: CGFloat) -> CGFloat {
        let w = width.rounded()
        if let h = doc.heights[w] { return h }
        let container = layout.textContainers[0]
        container.size = NSSize(width: w, height: .greatestFiniteMagnitude)
        storage.setAttributedString(doc.text)
        layout.ensureLayout(for: container)
        let h = ceil(layout.usedRect(for: container).height)
        doc.heights[w] = h
        return h
    }
}

/// The reply's text view: read-only, selectable, no scroll view of its own (scrolling goes to the transcript).
final class ReplyNSTextView: NSTextView {
    convenience init() {
        let storage = NSTextStorage()
        let layout = ReplyLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        setAccessibilityRole(.staticText)
    }

    var replyLayout: ReplyLayoutManager? { layoutManager as? ReplyLayoutManager }

    /// Only what makes sense on read-only text: Copy and Select All.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    /// A click elsewhere in the transcript clears this reply's selection, as in a single document.
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        return super.resignFirstResponder()
    }
}

/// A reply's Markdown as one selectable AppKit text (ADR 0082).
struct ReplyTextView: NSViewRepresentable {
    let blocks: [MarkdownBlock]
    @Environment(\.theme) private var theme

    private var document: ReplyTextCache.Document { ReplyTextCache.document(blocks, style: ReplyTextStyle(theme)) }

    final class Coordinator { weak var shown: ReplyTextCache.Document? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ReplyNSTextView { ReplyNSTextView() }

    func updateNSView(_ view: ReplyNSTextView, context: Context) {
        let style = ReplyTextStyle(theme)
        let doc = document
        guard context.coordinator.shown !== doc else { return }
        context.coordinator.shown = doc
        view.replyLayout?.style = style
        view.linkTextAttributes = [.foregroundColor: style.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                   .cursor: NSCursor.pointingHand]
        view.textStorage?.setAttributedString(doc.text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReplyNSTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? theme.readableWidth
        return CGSize(width: width, height: ReplyTextCache.height(document, width: width))
    }
}
