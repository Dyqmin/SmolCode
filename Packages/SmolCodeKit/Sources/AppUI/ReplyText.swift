import AppKit
import Layouts
import ReadModel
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
    /// Inside padding of code cards and tables (`spacing.m`).
    var cardPadding: CGFloat
    /// Gap between a list marker and its text, above a heading, under a code label (`spacing.s`).
    var gap: CGFloat
    /// `PullRequestDirectory.version`: a PR title arriving builds the replies' text again (ADR 0153).
    var pullRequests = PullRequestDirectory.shared.version
    /// Cell padding and inline chip padding (`spacing.xs`).
    var tight: CGFloat
    /// One nesting step of a list, and a quote's indent (`spacing.ml`).
    var indentStep: CGFloat
    /// How far a list's text sits in from the paragraph edge, per level: the marker's gutter (2 × `spacing.ml`).
    var listIndent: CGFloat { indentStep * 2 }
    /// A table row's padding above and below its text (`spacing.s`, ADR 0087).
    var tableCellPadding: CGFloat { gap }
    /// Between wrapped lines in a table cell: half the prose's, so a row reads as one item (ADR 0087).
    var tableLineSpacing: CGFloat { lineSpacing / 2 }
    /// Card corners (`radius.medium`) and inline chip corners (3.5, `InlineCodeRenderer`).
    var cardRadius: CGFloat
    var chipRadius: CGFloat
    /// The readable column's width: tables split it between columns by their content.
    var columnWidth: CGFloat
    var ink: Bool
    /// Dark ink: washes are white over the dark shades (light ink and system use black).
    var darkInk: Bool
    var body: String
    var heading: String
    var link: String
    /// The theme's third text level, for labels in replies (a code block's language; ADR 0168).
    var textTertiary: String
    /// Font families from the theme (ADR 0089): the system font unless a preset says otherwise.
    var family: String
    var monoFamily: String

    init(_ theme: Theme) {
        prose = theme.type.prose
        lineSpacing = theme.type.proseLineSpacing
        blockSpacing = theme.type.blockSpacing
        code = theme.type.code
        cardPadding = theme.spacing.m
        gap = theme.spacing.s
        tight = theme.spacing.xs
        indentStep = theme.spacing.ml
        cardRadius = theme.radius.medium
        chipRadius = InlineCodeRenderer.radius
        columnWidth = theme.readableWidth
        ink = theme.surface == .ink
        darkInk = theme.isDarkInk
        body = theme.palette.body
        heading = theme.palette.heading
        link = theme.palette.link
        textTertiary = theme.palette.textTertiary
        family = theme.fonts.reply
        monoFamily = theme.fonts.replyMono
    }

    func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(family, size: size, weight: weight)
    }

    func mono(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(monoFamily, size: size, weight: weight)
    }

    var bodyColor: NSColor { ink ? NSColor(hex: body) : .labelColor }
    var headingColor: NSColor { ink ? NSColor(hex: heading) : .labelColor }
    var secondaryColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.6) : .secondaryLabelColor }
    /// Label text: the theme's tertiary level, which meets WCAG AA on every surface (ADR 0168).
    var tertiaryColor: NSColor { ink ? NSColor(hex: textTertiary) : .tertiaryLabelColor }
    /// The horizontal rule: a line, not text, so it stays fainter than the labels.
    var ruleColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.38) : .tertiaryLabelColor }
    var linkColor: NSColor { ink ? NSColor(hex: link) : .linkColor }
    /// A wash: primary at a low opacity (visual-design.md, "Wash").
    func wash(_ opacity: CGFloat) -> NSColor { (darkInk ? NSColor.white : NSColor.black).withAlphaComponent(opacity) }
    /// The hairline under a table row (ADR 0087): its cells' bottom border.
    var tableRuleColor: NSColor { wash(0.12) }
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
    /// The index of the `MarkdownBlock` a character belongs to: Copy rebuilds the selection's structure.
    static let replyBlock = NSAttributedString.Key("smolcode.replyBlock")
    /// A list item's marker ("•", "1.", "☐"), on its first character: drawn, not text, so it's neither
    /// selected nor copied (Copy writes the list structure instead).
    static let replyListMarker = NSAttributedString.Key("smolcode.replyListMarker")
}

/// Markdown blocks as one `NSAttributedString` in the transcript's look (visual-design.md), with the SwiftUI
/// renderer's sizes and spacing tokens. Cards, chips, bars and rules are attributes drawn by
/// `ReplyLayoutManager`: everything that reads as text is selectable text, and nothing else is.
enum ReplyTextBuilder {
    static func attributed(_ blocks: [MarkdownBlock], style s: ReplyTextStyle) -> NSAttributedString {
        build(blocks, style: s).text
    }

    /// A built reply and, per block, the text's length before it and the room a table above it left: what building a
    /// reply that grew again from one of its blocks needs (`build(_:style:resuming:from:)`).
    struct Built {
        let text: NSAttributedString
        let starts: [Int]
        let pending: [CGFloat]
    }

    /// Builds `blocks`. With `base`, built in the same style from blocks that are the same as these up to and including
    /// block `from`, it keeps base's text before block `from` and builds the rest: the same text as building it all (a
    /// streaming reply only grows at its end). Block `from` is built again because its last paragraph changes with the
    /// block after it.
    static func build(_ blocks: [MarkdownBlock], style s: ReplyTextStyle, resuming base: Built? = nil, from: Int = 0) -> Built {
        let resumed = base.flatMap { from > 0 && from < $0.starts.count && from < blocks.count ? $0 : nil }
        let out = resumed.map { NSMutableAttributedString(attributedString: $0.text.attributedSubstring(
            from: NSRange(location: 0, length: $0.starts[from]))) } ?? NSMutableAttributedString()
        var starts = resumed.map { Array($0.starts[..<from]) } ?? []
        var pending = resumed.map { Array($0.pending[..<from]) } ?? []
        let body = s.font(ofSize: s.prose)

        func paragraph(indent: CGFloat = 0, head: CGFloat? = nil, before: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = indent
            p.headIndent = head ?? indent
            p.lineSpacing = s.lineSpacing
            p.paragraphSpacingBefore = before
            // AppKit adds the line spacing under a paragraph's last line too; SwiftUI's gap doesn't include it.
            p.paragraphSpacing = s.blockSpacing - s.lineSpacing
            return p
        }
        /// The gap below a table: its cells carry no paragraph spacing (it would grow the cells), so the next
        /// block starts lower by this much.
        var pendingSpace: CGFloat = resumed?.pending[from] ?? 0
        /// Appends one block as its own paragraph(s). With `style` the block gets it; without, the block keeps
        /// the paragraph styles it carries (code: one style per line).
        func append(_ text: NSAttributedString, _ style: NSParagraphStyle?, block: Int) {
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
            out.addAttribute(.replyBlock, value: block, range: NSRange(location: start, length: out.length - start))
            if pendingSpace > 0, start < out.length {
                let first = (out.string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
                if let p = (out.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    p.paragraphSpacingBefore += pendingSpace
                    out.addAttribute(.paragraphStyle, value: p, range: first)
                }
            }
            pendingSpace = 0
        }

        /// Changes the paragraph style of the text so far's last paragraph.
        func adjustLast(_ change: (NSMutableParagraphStyle) -> Void) {
            guard out.length > 0 else { return }
            // The whole paragraph: an attribute's effective range isn't promised to be the longest one.
            let range = (out.string as NSString).paragraphRange(for: NSRange(location: out.length - 1, length: 0))
            guard let p = (out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?
                    .mutableCopy() as? NSMutableParagraphStyle else { return }
            change(p)
            out.addAttribute(.paragraphStyle, value: p, range: range)
        }

        for index in starts.count..<blocks.count {
            let block = blocks[index]
            starts.append(out.length)
            pending.append(pendingSpace)
            // Lists are tight inside and stand apart outside (ADR 0085): items a `spacing.xs` apart, a
            // `spacing.s` more after the list than between other blocks. Set, not added: a build that resumes sets
            // the item's spacing again.
            let isItem: (MarkdownBlock) -> Bool = { if case .listItem = $0 { true } else { false } }
            if index > 0, isItem(blocks[index - 1]) {
                if isItem(block) {
                    adjustLast { $0.paragraphSpacing = s.tight }
                } else {
                    adjustLast { $0.paragraphSpacing = s.blockSpacing - s.lineSpacing + s.gap }
                }
            }
            switch block {
            case .paragraph(let text):
                append(inline(text, font: body, color: s.bodyColor, mono: s.monoFamily), paragraph(), block: index)
            case .heading(let level, let text):
                let font = s.font(ofSize: s.prose + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold)
                append(inline(text, font: font, color: s.headingColor, mono: s.monoFamily), paragraph(before: index == 0 ? 0 : s.gap), block: index)
            case .listItem(let depth, let marker, let text):
                // The text is indented a gutter per level; the marker is drawn in the gutter (ADR 0085).
                let head = CGFloat(depth + 1) * s.listIndent
                let line = NSMutableAttributedString(attributedString: inline(text, font: body, color: s.bodyColor, mono: s.monoFamily))
                if line.length == 0 { line.append(NSAttributedString(string: "\u{200B}", attributes: [.font: body])) }
                line.addAttribute(.replyListMarker, value: marker, range: NSRange(location: 0, length: 1))
                append(line, paragraph(indent: head, head: head), block: index)
            case .quote(let text):
                let line = NSMutableAttributedString(attributedString: inline(text, font: body, color: s.secondaryColor, mono: s.monoFamily))
                line.addAttribute(.replyQuote, value: true, range: NSRange(location: 0, length: line.length))
                append(line, paragraph(indent: s.cardPadding), block: index)
            case .rule:
                append(NSAttributedString(string: "\u{200B}", attributes: [.font: body, .foregroundColor: s.bodyColor, .replyRule: true]), paragraph(), block: index)
            case .code(let language, let code, let highlighted):
                append(codeBlock(code, language: language, highlighted: highlighted, style: s), nil, block: index)
            case .table(let header, let rows):
                if let table = table(header: header, rows: rows, style: s) {
                    append(table, nil, block: index)
                    pendingSpace = s.blockSpacing
                }
            }
        }
        // No gap below the reply's last block; code keeps its card's bottom padding.
        let lastIsCode = out.length > 0 && out.attribute(.replyCodeBlock, at: out.length - 1, effectiveRange: nil) != nil
        adjustLast { $0.paragraphSpacing = lastIsCode ? s.cardPadding : 0 }
        return Built(text: out, starts: starts, pending: pending)
    }

    /// A bullet's dot: about a third of the text's size (5.5 pt next to 15 pt prose), on a half point.
    static func bulletDiameter(_ s: ReplyTextStyle) -> CGFloat { (s.prose * 0.36 * 2).rounded() / 2 }

    static func markerFont(_ s: ReplyTextStyle) -> NSFont { .monospacedDigitSystemFont(ofSize: s.prose, weight: .regular) }

    /// The label above code, drawn inside the card (not text, so it isn't copied with the code).
    static func labelFont(_ s: ReplyTextStyle) -> NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .medium) }

    /// Code: one paragraph per line, highlighted with the transcript's palette; the first line has room above
    /// for the card's padding and label, the last room below for padding and the block gap.
    private static func codeBlock(_ code: String, language: String?, highlighted: AttributedString?, style s: ReplyTextStyle) -> NSAttributedString {
        let font = s.mono(ofSize: s.code, weight: .regular)
        let text = NSMutableAttributedString(string: code.isEmpty ? " " : code, attributes: [.font: font, .foregroundColor: s.bodyColor])
        // The colors `MarkdownBlocks.parse` already worked out (highlighting runs once per block).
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

    /// A table as `NSTextTable` cells, like the desktop app's (ADR 0087): prose-sized text, a semibold header,
    /// a hairline under every row but the last, no card. The first and last columns line up with the text
    /// around the table; columns are `2 × spacing.m` apart.
    private static func table(header: [AttributedString], rows: [[AttributedString]], style s: ReplyTextStyle) -> NSAttributedString? {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return nil }
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        let font = s.font(ofSize: s.prose)
        let bold = s.font(ofSize: s.prose, weight: .semibold)
        let all = [header] + rows
        let texts = all.enumerated().map { r, cells in
            (0..<columns).map { c in inline(cells.indices.contains(c) ? cells[c] : AttributedString(), font: r == 0 ? bold : font, color: s.bodyColor, mono: s.monoFamily) }
        }
        // Padding in percent of the column, so a narrower column scales the table instead of overflowing it.
        let percent = { (points: CGFloat) in points / s.columnWidth * 100 }
        let widths = columnWidths(texts, padding: s.cardPadding, total: s.columnWidth)
        let out = NSMutableAttributedString()
        let lastRow = rows.count
        for r in all.indices {
            for c in 0..<columns {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                let leading = c == 0 ? 0 : s.cardPadding, trailing = c == columns - 1 ? 0 : s.cardPadding
                block.setValue(percent(widths[c] - leading - trailing), type: .percentageValueType, for: .width)
                block.setWidth(percent(leading), type: .percentageValueType, for: .padding, edge: .minX)
                block.setWidth(percent(trailing), type: .percentageValueType, for: .padding, edge: .maxX)
                block.setWidth(s.tableCellPadding, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(s.tableCellPadding, type: .absoluteValueType, for: .padding, edge: .maxY)
                if r != lastRow {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    block.setBorderColor(s.tableRuleColor, for: .maxY)
                }
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                p.lineSpacing = s.tableLineSpacing
                // A line of only code (SF Mono at 0.9) would be shorter than one with text, and its chips would
                // run into the next line's: every line is at least as tall as the text's.
                p.minimumLineHeight = lineHeight(font)
                let cell = NSMutableAttributedString(attributedString: texts[r][c])
                if !(r == rows.count && c == columns - 1) { cell.append(NSAttributedString(string: "\n")) }
                cell.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: cell.length))
                out.append(cell)
            }
        }
        out.addAttribute(.replyTable, value: true, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Column widths (padding included) that add up to `total`, sized by content the way browsers size an
    /// auto table: each column gets at least its longest word, and the rest goes where text is longest, so a
    /// column that fits on one line doesn't wrap (ADR 0087).
    static func columnWidths(_ cells: [[NSAttributedString]], padding: CGFloat, total: CGFloat) -> [CGFloat] {
        guard let columns = cells.first?.count, columns > 0 else { return [] }
        var minimum = [CGFloat](repeating: 0, count: columns), maximum = minimum
        let breaks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}"))
        for row in cells {
            for (c, text) in row.enumerated() {
                let pad = (c == 0 ? 0 : padding) + (c == columns - 1 ? 0 : padding)
                maximum[c] = max(maximum[c], ceil(text.size().width) + pad)
                let ns = text.string as NSString
                var start = 0
                for i in 0...ns.length {
                    let atBreak = i == ns.length || (UnicodeScalar(ns.character(at: i)).map(breaks.contains) ?? false)
                    guard atBreak else { continue }
                    if i > start { minimum[c] = max(minimum[c], ceil(text.attributedSubstring(from: NSRange(location: start, length: i - start)).size().width) + pad) }
                    start = i + 1
                }
            }
        }
        // Headers stay on one line while they fit: a wrapped header reads worse than a wrapped cell.
        let headed = zip(minimum, maximum.indices.map { c in
            ceil(cells[0][c].size().width) + (c == 0 ? 0 : padding) + (c == columns - 1 ? 0 : padding)
        }).map { max($0, $1) }
        if headed.reduce(0, +) <= total { minimum = headed }
        let maxSum = maximum.reduce(0, +), minSum = minimum.reduce(0, +)
        if maxSum <= total { return maximum.map { $0 / maxSum * total } }
        if minSum >= total { return minimum.map { $0 / minSum * total } }
        let extra = maxSum - minSum
        return zip(minimum, maximum).map { lo, hi in lo + (extra > 0 ? (hi - lo) / extra * (total - minSum) : 0) }
    }

    /// The height AppKit gives a line of `font` alone.
    static func lineHeight(_ font: NSFont) -> CGFloat { NSLayoutManager().defaultLineHeight(for: font) }

    /// Inline code with places to wrap: before a `.` and after a `/` (zero-width spaces, which selection and
    /// Copy skip), so a long path or call wraps between its parts, not mid-name (ADR 0087).
    static func codeBreaks(_ code: String) -> String {
        var out = ""
        var previous: Character?
        for ch in code {
            if ch == ".", let previous, previous != ".", previous != " " { out.append("\u{200B}") }
            out.append(ch)
            if ch == "/" { out.append("\u{200B}") }
            previous = ch
        }
        return out
    }

    /// Inline code's size next to text of `size`: 0.9 of it, on a half point (13.5 next to 15 pt prose).
    static func inlineCodeSize(_ size: CGFloat) -> CGFloat { (size * 0.9 * 2).rounded() / 2 }

    /// Inline runs: bold, italic, code (a chip, with a thin space each side), links, strikethrough.
    static func inline(_ s: AttributedString, font: NSFont, color: NSColor, mono: String = FontTokens.systemMono) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var previousLink: URL?
        for run in s.runs {
            defer { previousLink = run.link }
            let text = String(s[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            let code = intent.contains(.code)
            if code {
                // Monospaced a step smaller than the text around it, so it reads the same size: SF Mono's
                // letters are taller and wider than SF Pro's (ADR 0084). Bold stays for **`code`**.
                f = FontFamily.nsFont(mono, size: inlineCodeSize(font.pointSize), weight: traits.contains(.bold) ? .bold : .regular)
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
            // A pull request link (ADR 0153): the PR glyph before it, "repo#N" for a bare URL, and its title once
            // the PR App tools know it. Only before the link's first run.
            if let link = run.link, let pr = PullRequests.ref(link) {
                let info = PullRequestDirectory.shared.info(for: pr.url)
                if previousLink != link {
                    let glyph = NSMutableAttributedString(attributedString: PullRequestDirectory.glyph(for: f))
                    glyph.addAttribute(.link, value: link, range: NSRange(location: 0, length: glyph.length))
                    out.append(glyph)
                }
                out.append(NSAttributedString(string: PullRequestDirectory.linkText(text, ref: pr, info: info), attributes: attrs))
                continue
            }
            if code { out.append(thin) }
            out.append(NSAttributedString(string: code ? codeBreaks(text) : text, attributes: attrs))
            if code { out.append(thin) }
        }
        return out
    }
}

/// Draws what the attributes mark, under the glyphs: code and table cards, inline chips, quote bars, rules.
final class ReplyLayoutManager: NSLayoutManager {
    var style: ReplyTextStyle?

    override init() {
        super.init()
        typesetter = ReplyTypesetter()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        typesetter = ReplyTypesetter()
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let style, let storage = textStorage, let container = textContainers.first else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let width = container.size.width

        // Only the code blocks the drawn glyphs are in, each to its full extent (a card can start above them).
        // Walking the whole reply instead cost most of each redraw of a long reply (ADR 0138).
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.replyCodeBlock, in: chars) { value, clipped, _ in
            guard let label = value as? String else { return }
            var range = clipped
            _ = storage.attribute(.replyCodeBlock, at: clipped.location, longestEffectiveRange: &range, in: all)
            let rect = blockRect(range, width: width, origin: origin, extraTop: style.cardPadding + labelRoom(label, style),
                                 extraBottom: style.cardPadding)
            style.wash(0.05).setFill()
            NSBezierPath(roundedRect: rect, xRadius: style.cardRadius, yRadius: style.cardRadius).fill()
            if !label.isEmpty {
                NSAttributedString(string: label, attributes: [.font: ReplyTextBuilder.labelFont(style), .foregroundColor: style.tertiaryColor])
                    .draw(at: NSPoint(x: rect.minX + style.cardPadding, y: rect.minY + style.cardPadding))
            }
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
            style.ruleColor.setFill()
            NSRect(x: rect.minX, y: rect.midY.rounded(), width: rect.width, height: 1).fill()
        }
        storage.enumerateAttribute(.replyInlineCode, in: chars) { value, range, _ in
            guard value != nil, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            style.wash(0.1).setFill()
            // One chip per line the span is on, around its glyphs only (a line break inside the span leaves
            // the rest of the line empty), from the font's ascender to its descender around the baseline.
            for rect in glyphRects(range, trimmingSpaces: true) {
                let chip = NSRect(x: rect.minX - InlineCodeRenderer.padding.width, y: rect.baseline - font.ascender - InlineCodeRenderer.padding.height,
                                  width: rect.width + 2 * InlineCodeRenderer.padding.width,
                                  height: font.ascender - font.descender + 2 * InlineCodeRenderer.padding.height)
                NSBezierPath(roundedRect: chip.offsetBy(dx: origin.x, dy: origin.y), xRadius: style.chipRadius, yRadius: style.chipRadius).fill()
            }
        }
        storage.enumerateAttribute(.replyListMarker, in: chars) { value, range, _ in
            guard let marker = value as? String, let p = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let textFont = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = origin.y + fragment.minY + location(forGlyphAt: glyph).y
            let gutter = origin.x + p.firstLineHeadIndent - style.listIndent
            if marker == "•" {
                // A dot in the text's color, centered on the x-height: filled at the first level, a ring below
                // it (ADR 0085).
                let depth = Int((p.firstLineHeadIndent / style.listIndent).rounded()) - 1
                let d = ReplyTextBuilder.bulletDiameter(style)
                let dot = NSRect(x: gutter + style.gap, y: baseline - textFont.xHeight / 2 - d / 2, width: d, height: d)
                style.bodyColor.set()
                if depth == 0 {
                    NSBezierPath(ovalIn: dot).fill()
                } else {
                    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
                    ring.lineWidth = 1
                    ring.stroke()
                }
                return
            }
            // Numbers end a gap before the text (9. and 10. align); checkboxes sit where a bullet would.
            let font = ReplyTextBuilder.markerFont(style)
            let width = ceil((marker as NSString).size(withAttributes: [.font: font]).width)
            let x = marker.hasSuffix(".") ? origin.x + p.firstLineHeadIndent - style.gap - width : gutter + style.gap
            NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: marker.hasSuffix(".") ? style.bodyColor : style.secondaryColor])
                .draw(at: NSPoint(x: x, y: baseline - font.ascender))
        }
        // The selection, drawn here instead of by the text view (whose highlight is clear): around the glyphs,
        // line by line, not across empty space, paragraph gaps or a line's end, like the desktop app.
        if let view = firstTextView, let selected = view.selectedRanges.first?.rangeValue, selected.length > 0 {
            let active = view.window?.isKeyWindow == true && view.window?.firstResponder === view
            (active ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).setFill()
            for r in selectionRects(NSIntersectionRange(selected, chars)) { r.offsetBy(dx: origin.x, dy: origin.y).fill() }
        }
    }

    /// AppKit fills selections (and `.backgroundColor` runs, which replies don't use) through here, across whole
    /// line fragments; `drawBackground` draws the selection instead, around the glyphs. A text block's borders are
    /// filled through here too: a table row's hairline, in its own colour, is let through.
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        guard let style, color == style.tableRuleColor else { return }
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        // Cells meet between whole points, which on a 1x display is inside a pixel: both drew it, a brighter dot in the
        // translucent line. Edges snap down to device pixels, so it goes to the right-hand cell only. Down, not up:
        // AppKit clips a middle row's rect to its cell, so one that ends further right would leave a gap.
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setShouldAntialias(false)
        color.setFill()
        func snap(_ v: CGFloat) -> CGFloat { (v + 0.001).rounded(.down) }
        for r in UnsafeBufferPointer(start: rectArray, count: rectCount) {
            let d = cg.convertToDeviceSpace(r)
            let x = snap(d.minX)
            let pixels = CGRect(x: x, y: snap(d.minY), width: snap(d.maxX) - x, height: max(1, d.height.rounded()))
            cg.convertToUserSpace(pixels).fill(using: .sourceOver)
        }
    }

    /// The rects a selection of `chars` is drawn in: per line, from the first to the last selected glyph
    /// (line breaks and the spaces a line wraps at left out), as tall as the line's text, not its paragraph
    /// spacing.
    func selectionRects(_ chars: NSRange) -> [NSRect] {
        glyphRects(chars, trimmingSpaces: true).map { NSRect(x: $0.minX, y: $0.lineTop, width: $0.width, height: $0.lineHeight) }
    }

    struct LineRect {
        var minX: CGFloat, width: CGFloat
        /// The line's text (its used rect, without paragraph spacing) and its baseline.
        var lineTop: CGFloat, lineHeight: CGFloat, baseline: CGFloat
    }

    /// Where `chars` sits, one rect per line it's on: from its first to its last glyph on that line, without
    /// line breaks, zero-width spaces and (with `trimmingSpaces`) the spaces where the line wraps.
    func glyphRects(_ chars: NSRange, trimmingSpaces: Bool) -> [LineRect] {
        guard chars.length > 0, let storage = textStorage, let container = textContainers.first else { return [] }
        let ns = storage.string as NSString
        var trailing: Set<unichar> = [0x0A, 0x2028, 0x200B]
        if trimmingSpaces { trailing.formUnion([0x20, 0x09]) }
        let glyphs = glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var rects: [LineRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, lineGlyphs, _ in
            var part = NSIntersectionRange(lineGlyphs, glyphs)
            while part.length > 0, trailing.contains(ns.character(at: self.characterIndexForGlyph(at: NSMaxRange(part) - 1))) {
                part.length -= 1
            }
            guard part.length > 0 else { return }
            let baseline = fragment.minY + self.location(forGlyphAt: lineGlyphs.location).y
            self.enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: part, in: container) { rect, _ in
                let top = max(rect.minY, used.minY), bottom = min(rect.maxY, used.maxY)
                guard bottom > top else { return }
                rects.append(LineRect(minX: rect.minX, width: rect.width, lineTop: top, lineHeight: bottom - top, baseline: baseline))
            }
        }
        return rects
    }

    /// Where a table sits: its cells' line fragments plus the last row's bottom padding (the fragments carry
    /// the rest), full width.
    /// (`boundsRect(for:glyphRange:)` returns zero until a view has drawn the table.)
    func tableRect(_ chars: NSRange, style: ReplyTextStyle, width: CGFloat) -> NSRect {
        let glyphs = glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
            top = min(top, rect.minY)
            bottom = max(bottom, rect.maxY)
        }
        guard top <= bottom else { return .zero }
        return NSRect(x: 0, y: top, width: width, height: bottom - top + style.tableCellPadding)
    }

    private func labelRoom(_ label: String, _ s: ReplyTextStyle) -> CGFloat {
        label.isEmpty ? 0 : ceil(ReplyTextBuilder.labelFont(s).boundingRectForFont.height) + s.gap
    }

    /// Every code card: its characters, its rect in the container (origin zero) and its language label.
    func codeCards() -> [(range: NSRange, rect: NSRect, label: String)] {
        guard let style, let storage = textStorage, let container = textContainers.first else { return [] }
        var cards: [(NSRange, NSRect, String)] = []
        storage.enumerateAttribute(.replyCodeBlock, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let label = value as? String else { return }
            let rect = blockRect(range, width: container.size.width, origin: .zero,
                                 extraTop: style.cardPadding + labelRoom(label, style), extraBottom: style.cardPadding)
            cards.append((range, rect, label))
        }
        return cards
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

/// TextKit gives the text's first paragraph no spacing before it. A code block's first line has its card's padding and
/// language label there (`ReplyTextBuilder.codeBlock`), so a reply starting with one had its card's top cut off. Its
/// text then starts below the top of the container: heights are measured to the used rect's bottom, not its height.
final class ReplyTypesetter: NSATSTypesetter {
    override func paragraphSpacing(beforeGlyphAt glyphIndex: Int, withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        let spacing = super.paragraphSpacing(beforeGlyphAt: glyphIndex, withProposedLineFragmentRect: rect)
        guard glyphIndex == 0, let text = attributedString, text.length > 0,
              text.attribute(.replyCodeBlock, at: 0, effectiveRange: nil) != nil else { return spacing }
        return currentParagraphStyle?.paragraphSpacingBefore ?? spacing
    }
}

/// Builds, caches and measures reply text without a view: row heights in the transcript come from here, so
/// measuring a row never creates an `NSTextView`.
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

    /// A transcript row's text by the row (`replyTextRow`): a row's lines never change, so its Session, offset and line
    /// count name its text. Found by the blocks instead, a row decoded again (the decoded-row cache holds 200, so a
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

    static func document(_ blocks: [MarkdownBlock], style: ReplyTextStyle, row: String?, streaming: Bool = false) -> Document {
        guard let row else { return document(blocks, style: style, streaming: streaming) }
        let key = RowKey(row, style)
        if let d = byRow.object(forKey: key) { return d }
        let d = document(blocks, style: style)
        byRow.setObject(d, forKey: key)
        return d
    }

    /// One measuring layout per width (up to 8): a row is measured at more than one width per update (SwiftUI's
    /// proposals), and one shared container flipping between them threw away its layout every time, so a
    /// streaming reply could never be laid out from its changed paragraph only (`replaceText`).
    private final class Measurer {
        let storage = NSTextStorage()
        let layout = ReplyLayoutManager()
        let container: NSTextContainer
        var used = 0
        /// The text `storage` holds.
        weak var document: Document?
        init(width: CGFloat) {
            container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
        }
    }
    private static var measurers: [CGFloat: Measurer] = [:]
    private static var uses = 0

    /// The text's height at `width`, as `ReplyNSTextView` lays it out.
    static func height(_ doc: Document, width: CGFloat) -> CGFloat {
        let w = width.rounded()
        if let h = doc.heights[w] { return h }
        uses += 1
        let m = measurers[w] ?? {
            if measurers.count >= 8, let oldest = measurers.min(by: { $0.value.used < $1.value.used })?.key {
                measurers.removeValue(forKey: oldest)
            }
            let m = Measurer(width: w)
            measurers[w] = m
            return m
        }()
        m.used = uses
        replaceText(of: m.storage, with: doc.text, known: doc.kept(over: m.document))
        m.document = doc
        m.layout.ensureLayout(for: m.container)
        let h = ceil(m.layout.usedRect(for: m.container).maxY)
        doc.heights[w] = h
        return h
    }
}

extension ReplyTextCache {
    /// The text's height at `width`, laid out by the text view showing it when there is one: given that width right
    /// after (a live resize re-measuring a visible row), the view then has no layout of its own to do. Measured apart
    /// as well, every visible reply was laid out twice on every frame of a resize. A view that doesn't get that width
    /// puts its text back at its own in its next layout pass (`ReplyNSTextView.layout`). Else like `height`.
    static func heightInView(_ doc: Document, width: CGFloat) -> CGFloat {
        let w = width.rounded()
        if let h = doc.heights[w] { return h }
        guard let view = doc.view, view.document === doc, view.window != nil, let layout = view.layoutManager,
              let container = view.textContainer else { return height(doc, width: w) }
        container.size = NSSize(width: w, height: container.size.height)
        layout.ensureLayout(for: container)
        if abs(view.bounds.width - w) > 0.5 { view.needsLayout = true }
        let h = ceil(layout.usedRect(for: container).maxY)
        doc.heights[w] = h
        return h
    }

    /// Puts `new` into `storage`, editing only what changed after the paragraph where the two first differ: the layout
    /// manager keeps the layout before the edit. A streaming reply only grows at its end, and setting its whole text
    /// laid it all out again on every update (a third of a long turn's CPU). The first `known` characters are the same
    /// in both, attributes and all (`Document.kept(over:)`), so they aren't compared: comparing a long reply's start on
    /// every update cost more and more.
    /// Returns whether it kept a prefix.
    @discardableResult
    static func replaceText(of storage: NSTextStorage, with new: NSAttributedString, known: Int = 0) -> Bool {
        let old = storage.string as NSString, next = new.string as NSString
        let limit = min(old.length, next.length)
        var common = min(known, limit)
        while common < limit, old.character(at: common) == next.character(at: common) { common += 1 }
        let start = common == 0 ? 0 : next.paragraphRange(for: NSRange(location: min(common, next.length - 1), length: 0)).location
        let unknown = NSRange(location: min(known, start), length: start - min(known, start))
        guard start > 0, unknown.length == 0
                || storage.attributedSubstring(from: unknown).isEqual(to: new.attributedSubstring(from: unknown)) else {
            storage.setAttributedString(new)
            return false
        }
        storage.replaceCharacters(in: NSRange(location: start, length: old.length - start),
                                  with: new.attributedSubstring(from: NSRange(location: start, length: next.length - start)))
        return true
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
        wantsLayer = true  // the fade's mask (ADR 0138)
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        // The layout manager draws the selection (`ReplyLayoutManager.selectionRects`).
        selectedTextAttributes = [.backgroundColor: NSColor.clear]
        setAccessibilityRole(.staticText)
    }

    var replyLayout: ReplyLayoutManager? { layoutManager as? ReplyLayoutManager }

    /// The text wraps at the view's own width. `ReplyTextCache.heightInView` lays a shown reply out at the width the
    /// transcript measures it at, which the view normally gets in the same layout pass; when it didn't (the column only
    /// passed through that width), the text stayed wrapped at it in the wider view, redrawn only where its new lines fell.
    override func layout() {
        super.layout()
        guard let container = textContainer, bounds.width > 0, abs(container.size.width - bounds.width) > 0.5 else { return }
        container.size = NSSize(width: bounds.width, height: container.size.height)
        needsDisplay = true
        if fade != nil { updateMask() }
    }

    // MARK: Code card buttons (ADR 0152)

    /// Copy, and Run for a shell block, at the top right of the code card under the pointer.
    private lazy var codeButtons: NSStackView = {
        let copy = Self.cardButton("doc.on.doc", "Copy", self, #selector(copyHoveredCode))
        let run = Self.cardButton("play", "Run in the Session's folder", self, #selector(runHoveredCode))
        let stack = NSStackView(views: [run, copy])
        stack.spacing = 2  // raw: AppKit view, the two icons sit close
        stack.isHidden = true
        addSubview(stack)
        return stack
    }()
    private var hoveredCode: (range: NSRange, label: String)?

    private static func cardButton(_ symbol: String, _ help: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(), target: target, action: action)
        b.isBordered = false
        b.bezelStyle = .accessoryBarAction
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = help
        b.setAccessibilityLabel(help)
        return b
    }

    static let shellLabels: Set<String> = ["bash", "sh", "zsh", "shell", "console", "fish"]

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["codeCards"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["codeCards": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let origin = textContainerOrigin
        let card = replyLayout?.codeCards().first { $0.rect.offsetBy(dx: origin.x, dy: origin.y).contains(point) }
        guard let card else { hideCodeButtons(); return }
        hoveredCode = (card.range, card.label)
        let rect = card.rect.offsetBy(dx: origin.x, dy: origin.y)
        let runs = quoteActions.runShell != nil && Self.shellLabels.contains(card.label.lowercased())
        codeButtons.arrangedSubviews.first?.isHidden = !runs
        let size = codeButtons.fittingSize
        let inset = replyLayout?.style?.gap ?? 4
        codeButtons.frame = NSRect(x: rect.maxX - size.width - inset, y: rect.minY + inset, width: size.width, height: size.height)
        codeButtons.isHidden = false
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hideCodeButtons()
    }

    private func hideCodeButtons() {
        hoveredCode = nil
        if !codeButtons.isHidden { codeButtons.isHidden = true }
    }

    private var hoveredCodeText: String? {
        guard let hovered = hoveredCode, let storage = textStorage, NSMaxRange(hovered.range) <= storage.length else { return nil }
        let text = (storage.string as NSString).substring(with: hovered.range).trimmingCharacters(in: .newlines)
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text
    }

    @objc private func copyHoveredCode() {
        guard let text = hoveredCodeText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func runHoveredCode() {
        guard let text = hoveredCodeText else { return }
        quoteActions.runShell?(text)
    }

    /// Claude links files as `[name](relative/or/absolute/path)`: those open in the Files panel (ADR 0141).
    override func clicked(onLink link: Any, at charIndex: Int) {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        if let url, quoteActions.openLink?(url) == true { return }
        super.clicked(onLink: link, at: charIndex)
    }

    // MARK: Fading in (ADR 0138)

    // The newest characters fade in under a mask on the view's layer: an opaque part over the settled text, and one
    // layer per group of characters whose opacity Core Animation springs from 0 to 1, starting when the group is
    // due (`ReplyFade` paces the starts). The app does no work per frame; it moves the mask's rects when the text
    // changes or wraps differently.
    private var fade: ReplyFade?
    private var fadeMask: CALayer?
    private let settledMask = CALayer()
    /// The layer of each fading group, by its first character, with the start it was made for.
    private var groupMasks: [Int: (begin: CFTimeInterval, layer: CALayer)] = [:]
    private var fadeDone: DispatchWorkItem?

    /// The text went from `old` to `new` characters. A streaming reply fades in what it gained; a reply drawn
    /// for the first time takes over the fade of the streaming text it continues (the in-flight row it replaces,
    /// or this row's own view before it was made again), and fades in only what that didn't have.
    func textChanged(from old: Int, to new: Int, first: Bool, streams: Bool, animates: Bool, spring: SpringToken,
                     text: NSAttributedString) {
        guard animates else {
            fade = nil
            updateMask()
            return
        }
        let now = CACurrentMediaTime()
        if first {
            if let (taken, length) = ReplyFadeHandoff.take(continuing: text, at: now) {
                fade = taken
                taken.grew(from: length, to: new, at: now)
            } else if streams, new <= ReplyFade.freshLimit {
                fade = ReplyFade(spring: spring)
                fade?.grew(from: 0, to: new, at: now)
            } else {
                fade = nil
            }
        } else if streams {
            if fade == nil { fade = ReplyFade(spring: spring) }
            fade?.grew(from: old, to: new, at: now)
        } else {
            fade?.grew(from: min(old, new), to: new, at: now)
        }
        if streams, let fade { ReplyFadeHandoff.note(ObjectIdentifier(self), text: text, fade: fade, at: now) }
        updateMask()
    }

    /// A resize doesn't scroll the transcript. NSTextView keeps its selection in view as it's resized (the insertion
    /// point, at the reply's start, when nothing is selected), so a column change (the sidebar or the environment card
    /// shown or hidden) moved the transcript 20–50 pt off its end, or off the row being read, after the table had put
    /// it back.
    private var resizing = false

    override func setFrameSize(_ newSize: NSSize) {
        let was = resizing
        resizing = true
        super.setFrameSize(newSize)
        resizing = was
        if fade != nil { updateMask() }
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        resizing ? false : super.scrollToVisible(rect)
    }

    private func clearMask() {
        guard fadeMask != nil else { return }
        layer?.mask = nil
        fadeMask = nil
        groupMasks = [:]
        settledMask.sublayers = nil
        fadeDone?.cancel()
        fadeDone = nil
    }

    /// Puts the mask's rects where the fading characters are now laid out.
    private func updateMask() {
        let now = CACurrentMediaTime()
        guard let fade, let start = fade.fadingStart(at: now), let layer, let layout = replyLayout,
              let container = textContainer, let length = textStorage?.length, start < length, bounds.width > 0 else {
            clearMask()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let mask = fadeMask ?? {
            let m = CALayer()
            m.addSublayer(settledMask)
            layer.mask = m
            fadeMask = m
            return m
        }()
        mask.frame = layer.bounds
        mask.isGeometryFlipped = isFlipped != layer.isGeometryFlipped
        settledMask.frame = mask.bounds

        layout.ensureLayout(for: container)
        let origin = textContainerOrigin
        let width = bounds.width
        // Settled: everything above the first fading character's line, that line up to it, and below the text.
        let startGlyph = layout.glyphIndexForCharacter(at: start)
        let firstLine = layout.lineFragmentRect(forGlyphAt: startGlyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        let startX = firstLine.minX + layout.location(forGlyphAt: startGlyph).x
        let lastLine = layout.lineFragmentRect(forGlyphAt: max(0, layout.numberOfGlyphs - 1), effectiveRange: nil)
            .offsetBy(dx: origin.x, dy: origin.y)
        let bottom = max(lastLine.maxY, layout.extraLineFragmentRect.maxY + origin.y)
        Self.setRects(settledMask, [
            NSRect(x: 0, y: 0, width: width, height: firstLine.minY),
            NSRect(x: 0, y: firstLine.minY, width: startX, height: firstLine.height),
            NSRect(x: 0, y: bottom, width: width, height: max(0, bounds.height - bottom)),
        ])

        // Each group's part of each line it's on; a group starting a line takes the gutter (list markers, quote
        // bars, card edges), and the line's last part runs to the edge, so cards fade in with their text.
        var live = Set<Int>()
        for (i, group) in fade.groups.enumerated() {
            let chars = fade.range(of: i, length: length)
            guard chars.length > 0 else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            var rects: [NSRect] = []
            layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, _ in
                let part = NSIntersectionRange(lineGlyphs, glyphs)
                guard part.length > 0 else { return }
                let x0 = part.location == lineGlyphs.location ? 0 : rect.minX + layout.location(forGlyphAt: part.location).x
                let x1 = NSMaxRange(part) >= NSMaxRange(lineGlyphs) ? width
                    : rect.minX + layout.location(forGlyphAt: NSMaxRange(part)).x
                rects.append(NSRect(x: x0, y: rect.minY, width: max(0, x1 - x0), height: rect.height)
                    .offsetBy(dx: x0 == 0 ? 0 : origin.x, dy: origin.y))
            }
            live.insert(group.location)
            let groupLayer: CALayer
            if let existing = groupMasks[group.location], existing.begin == group.begin {
                groupLayer = existing.layer
            } else {
                groupMasks[group.location]?.layer.removeFromSuperlayer()
                groupLayer = CALayer()
                groupLayer.add(fade.animation(from: group.begin), forKey: "fade")
                mask.addSublayer(groupLayer)
                groupMasks[group.location] = (group.begin, groupLayer)
            }
            groupLayer.frame = mask.bounds
            Self.setRects(groupLayer, rects)
        }
        for (location, entry) in groupMasks where !live.contains(location) {
            entry.layer.removeFromSuperlayer()
            groupMasks[location] = nil
        }

        // When the last group is at full ink the mask goes.
        fadeDone?.cancel()
        let done = DispatchWorkItem { [weak self] in self?.updateMask() }
        fadeDone = done
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, fade.end - now + 0.02), execute: done)
    }

    /// `layer`'s sublayers become opaque `rects`, reusing the ones it has.
    private static func setRects(_ layer: CALayer, _ rects: [NSRect]) {
        let rects = rects.filter { $0.width > 0 && $0.height > 0 }
        var subs = layer.sublayers ?? []
        while subs.count > rects.count { subs.removeLast().removeFromSuperlayer() }
        while subs.count < rects.count {
            let r = CALayer()
            r.backgroundColor = CGColor(gray: 0, alpha: 1)
            layer.addSublayer(r)
            subs.append(r)
        }
        for (sub, rect) in zip(subs, rects) where sub.frame != rect { sub.frame = rect }
    }

    /// What's shown: Copy writes its blocks' structure, not the drawn text.
    var document: ReplyTextCache.Document?

    /// The view's own invalidation covers full-width line rects; the drawn selection can sit anywhere in them.
    /// Only when a selection was or is drawn: marking the whole view makes the layout manager lay out all of it, and
    /// setting a new reply's text resets an empty selection (most of a fresh row's cost while scrolling).
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let hadSelection = selectedRanges.contains { $0.rangeValue.length > 0 }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if hadSelection || ranges.contains(where: { $0.rangeValue.length > 0 }) { needsDisplay = true }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    /// The cell shows another row: nothing of the one before stays but the view.
    func startRow() {
        endSelection()
        hideCodeButtons()
        fade = nil
        clearMask()
    }

    /// Copy (and dragging the selection out) writes HTML and Markdown built from the reply's blocks, like the
    /// desktop app: lists stay lists and code stays code wherever it's pasted (ADR 0083).
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.html, .string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let document, let storage = textStorage else { return super.writeSelection(to: pboard, types: types) }
        let range = selectedRange()
        guard range.length > 0 else { return false }
        let copy = ReplyClipboard.render(storage, blocks: document.blocks, range: range)
        pboard.declareTypes([.html, .string], owner: nil)
        pboard.setString(copy.html, forType: .html)
        pboard.setString(copy.markdown, forType: .string)
        return true
    }

    /// Quote and Ask in Side Chat (ADR 0110), set by `ReplyTextView`.
    var quoteActions = ReplyQuoteActions()

    /// Only what makes sense on read-only text: Quote and Ask in Side Chat (with a selection), Copy and Select All.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        // A link to a file (ADR 0141): its file's items first, like a token's.
        if let path = linkedFile(at: event), let action = quoteActions.fileAction {
            for item in FileMentionAction.menuItems({ action(path, $0) }) { menu.addItem(item) }
            menu.addItem(.separator())
        }
        if quoteActions.quote != nil {
            menu.addItem(withTitle: "Quote", action: #selector(quoteSelection(_:)), keyEquivalent: "")
        }
        if quoteActions.askInSideChat != nil {
            menu.addItem(withTitle: "Ask in Side Chat", action: #selector(askInSideChat(_:)), keyEquivalent: "")
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    private func linkedFile(at event: NSEvent) -> String? {
        guard let resolve = quoteActions.linkedFile, let storage = textStorage, storage.length > 0 else { return nil }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard index < storage.length else { return nil }
        let link = storage.attribute(.link, at: index, effectiveRange: nil)
        guard let url = (link as? URL) ?? (link as? String).flatMap({ URL(string: $0) }) else { return nil }
        return resolve(url)
    }

    /// The selected text, plain (`QuoteText` drops what the layout added).
    private var selectedPlainText: String? {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return nil }
        let text = QuoteText.clean((storage.string as NSString).substring(with: range))
        return text.isEmpty ? nil : text
    }

    @objc func quoteSelection(_ sender: Any?) {
        if let text = selectedPlainText { quoteActions.quote?(text) }
    }

    @objc func askInSideChat(_ sender: Any?) {
        if let text = selectedPlainText { quoteActions.askInSideChat?(text) }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(quoteSelection(_:)) || item.action == #selector(askInSideChat(_:)) {
            return selectedPlainText != nil
        }
        return super.validateMenuItem(item)
    }

    /// A click elsewhere in the transcript clears this reply's selection, as in a single document.
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        needsDisplay = true
        return super.resignFirstResponder()
    }
}

extension NSTextView {
    /// Drops the selection, and the keyboard focus that goes with it.
    func endSelection() {
        if let window, window.firstResponder === self { window.makeFirstResponder(nil) }
        if selectedRanges.contains(where: { $0.rangeValue.length > 0 }) { setSelectedRange(NSRange(location: 0, length: 0)) }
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

/// The newest characters of a streaming reply, paced and fading in on the theme's spring (ADR 0138). Each change's
/// new characters are cut into groups of `groupSize` (bigger for a burst), and each group gets a start: spread over the time the text
/// takes to arrive (the rate measured as it goes), never more than `maxLag` behind it. From its start a group goes
/// from clear to full ink along the spring's step response, up to its first crossing (`duration`). The text view
/// masks the groups (`ReplyNSTextView.updateMask`); Core Animation runs the fades.
final class ReplyFade {
    /// A first text this short fades in; longer, it's a reply shown again (scrolled back into view), drawn at once.
    static let freshLimit = 64
    /// Characters per mask layer.
    static let groupSize = 3
    /// The most groups one change adds: a burst (thousands of characters after a tool call) gets bigger groups,
    /// not hundreds of layers at once.
    static let maxGroupsPerChange = 15
    /// The most a change's last group starts after the change, and the most a change waits for the one before.
    static let maxLag = 0.2
    /// Added to the catch-up speed, so a change is never spread thin.
    static let minRate = 60.0
    /// How quickly the measured rate follows a change, in seconds.
    static let smoothing = 0.4

    struct Group: Equatable { var location: Int; var begin: CFTimeInterval }
    /// Where each group's characters start, and when it starts to fade in; ascending.
    private(set) var groups: [Group] = []
    let token: SpringToken
    let duration: CFTimeInterval
    private var rate = 0.0
    private var lastArrival: CFTimeInterval?
    private var nextFree: CFTimeInterval = 0

    init(spring token: SpringToken) {
        self.token = token
        duration = Self.duration(of: Spring(mass: token.mass, stiffness: token.stiffness, damping: token.damping))
    }

    private init(copying other: ReplyFade) {
        token = other.token
        duration = other.duration
        groups = other.groups
        rate = other.rate
        lastArrival = other.lastArrival
        nextFree = other.nextFree
    }

    func copy() -> ReplyFade { ReplyFade(copying: self) }

    /// The time the spring first reaches its target (or settles, without overshoot).
    private static func duration(of spring: Spring) -> CFTimeInterval {
        let limit = min(spring.settlingDuration, 2)
        var t = 0.0
        while t < limit {
            if spring.value(target: 1.0, time: t) >= 0.995 { return t }
            t += 1.0 / 240
        }
        return limit
    }

    /// The fade of a group starting at `begin` (host time), on the spring; clear before it starts.
    func animation(from begin: CFTimeInterval) -> CAAnimation {
        let a = CASpringAnimation(keyPath: "opacity")
        a.mass = token.mass
        a.stiffness = token.stiffness
        a.damping = token.damping
        a.fromValue = 0
        a.toValue = 1
        a.duration = duration
        a.beginTime = begin
        a.fillMode = .backwards
        return a
    }

    /// The text went from `old` to `new` characters: what's past `old` is new.
    func grew(from old: Int, to new: Int, at t: CFTimeInterval) {
        groups.removeAll { $0.location >= min(old, new) }
        guard new > old else { return }
        let added = new - old
        if let last = lastArrival {
            let interval = max(t - last, 0.001)
            // Chunks landing together (a burst) barely move the rate; a pause sets it to the new pace.
            let instant = min(Double(added) / interval, 5000)
            rate = rate == 0 ? instant : rate + (instant - rate) * min(1, interval / Self.smoothing)
        }
        lastArrival = t
        let start = max(t, min(nextFree, t + Self.maxLag))
        let span = Double(added) / max(rate, Double(added) / Self.maxLag + Self.minRate)
        let size = max(Self.groupSize, (added + Self.maxGroupsPerChange - 1) / Self.maxGroupsPerChange)
        for k in stride(from: 0, to: added, by: size) {
            groups.append(Group(location: old + k, begin: start + span * Double(k) / Double(added)))
        }
        nextFree = start + span
    }

    /// When the last character is at full ink.
    var end: CFTimeInterval { (groups.last?.begin ?? 0) + duration }

    /// Where the characters still fading start, dropping groups that are done.
    func fadingStart(at now: CFTimeInterval) -> Int? {
        if let done = groups.lastIndex(where: { now - $0.begin >= duration }) { groups.removeFirst(done + 1) }
        return groups.first?.location
    }

    /// The characters of the `i`th group in a text of `length`.
    func range(of i: Int, length: Int) -> NSRange {
        let lo = min(groups[i].location, length)
        let hi = min(i + 1 < groups.count ? groups[i + 1].location : length, length)
        return NSRange(location: lo, length: max(0, hi - lo))
    }
}

/// A streaming reply's fade, for the view that draws its text next: the JSONL row that replaces the in-flight
/// row, or the in-flight row's view made again. Without it the end of the reply popped to full ink at the swap.
@MainActor
enum ReplyFadeHandoff {
    private struct Entry { var text: NSAttributedString; var fade: ReplyFade; var time: CFTimeInterval }
    private static var entries: [ObjectIdentifier: Entry] = [:]
    /// How long after its last change a streaming view's fade can be taken over.
    static let window: CFTimeInterval = 0.5

    static func note(_ view: ObjectIdentifier, text: NSAttributedString, fade: ReplyFade, at now: CFTimeInterval) {
        prune(now)
        entries[view] = Entry(text: text, fade: fade, time: now)
    }

    /// A copy of the newest fade whose text `text` starts with, and that text's length.
    static func take(continuing text: NSAttributedString, at now: CFTimeInterval) -> (ReplyFade, Int)? {
        prune(now)
        guard !entries.isEmpty else { return nil }
        let string = text.string as NSString
        let match = entries.values.filter { $0.text.length > 0 && string.hasPrefix($0.text.string) }.max { $0.time < $1.time }
        return match.map { ($0.fade.copy(), $0.text.length) }
    }

    private static func prune(_ now: CFTimeInterval) {
        entries = entries.filter { now - $0.value.time < window }
    }

    static func reset() { entries = [:] }
}
