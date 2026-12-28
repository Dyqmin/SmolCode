import AppKit
import Layouts
import ReadModel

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
