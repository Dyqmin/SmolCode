import AppKit
import CoreText

/// A reply's text laid out with Core Text (ADR 0160): each paragraph typeset once and only wrapped again when the
/// width changes. TextKit shapes every paragraph again at each new width, about ten times the work, which a live
/// resize paid on every frame for each reply on screen. Lines land exactly where `ReplyLayoutManager` puts them
/// (same breaks, heights, spacing and baselines; `ReplyFastTextTests` checks it), so a reply doesn't move when TextKit
/// takes over again, tables included. Text with an attachment or a block inside another isn't handled (`make` returns
/// nil): TextKit lays it out.
@MainActor
final class ReplyFastText {
    /// One laid-out line, in the text container's coordinates (flipped, origin at the top-left).
    struct Line {
        /// Its characters, without a paragraph's closing newline.
        let range: NSRange
        let line: CTLine?
        /// Where the line's text starts (the paragraph's indent).
        let x: CGFloat
        /// The line fragment: from the space above a paragraph's first line to the space below its last.
        let top: CGFloat, height: CGFloat
        /// The part the text takes (`lineFragmentUsedRect`): the line and its line spacing.
        let usedTop: CGFloat, usedHeight: CGFloat
        let baseline: CGFloat
    }

    private struct Paragraph {
        let range: NSRange
        let typesetter: CTTypesetter?
        let style: NSParagraphStyle
        /// Fonts by character run, for line heights.
        let fonts: [(range: NSRange, font: NSFont)]
        /// The table cell it's in (the builder's tables: one paragraph per cell).
        let cell: NSTextTableBlock?
        /// Cells of one shape (column, width, padding, borders, margins) have their text at the same place in them:
        /// `layTable` asks `NSTextTable` about each shape once.
        let shape: Int
    }

    /// What `NSTextTable` places a cell's text by.
    private struct CellShape: Hashable {
        let table: ObjectIdentifier
        let values: [CGFloat]
        init(_ block: NSTextTableBlock) {
            table = ObjectIdentifier(block.table)
            var values = [CGFloat(block.startingColumn), CGFloat(block.columnSpan)]
            for layer in [NSTextBlock.Layer.padding, .border, .margin] {
                for edge in [NSRectEdge.minX, .minY, .maxX, .maxY] {
                    values += [block.width(for: layer, edge: edge), CGFloat(block.widthValueType(for: layer, edge: edge).rawValue)]
                }
            }
            for dimension in [NSTextBlock.Dimension.width, .minimumWidth, .maximumWidth, .height, .minimumHeight, .maximumHeight] {
                values += [block.value(for: dimension), CGFloat(block.valueType(for: dimension).rawValue)]
            }
            self.values = values
        }
    }

    let text: NSAttributedString
    private let paragraphs: [Paragraph]
    /// A text container in a layout manager holding the text: `NSTextTable` finds its cells through it. Nothing is laid
    /// out in it.
    private lazy var tableContainer: NSTextContainer = {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        tableStorage = storage
        return container
    }()
    private var tableStorage: NSTextStorage?  // keeps the container's layout manager alive
    private var laidOut: (width: CGFloat, lines: [Line], height: CGFloat)?

    /// The text's characters, kept: an attributed string's `string` can be a new copy each time it's asked for, which
    /// cost a long reply's drawing more than the drawing (asked once per inline code span and line).
    private let chars: NSString

    private init(text: NSAttributedString, paragraphs: [Paragraph]) {
        self.text = text
        self.chars = text.string as NSString
        self.paragraphs = paragraphs
    }

    /// Nil for text this doesn't lay out like TextKit: attachments, text blocks other than one table cell per
    /// paragraph. `links`: what the text view shows links with (its `linkTextAttributes`), for drawing; it changes
    /// nothing in the layout.
    static func make(_ text: NSAttributedString, links: [NSAttributedString.Key: Any] = [:]) -> ReplyFastText? {
        let all = NSRange(location: 0, length: text.length)
        var supported = true
        text.enumerateAttributes(in: all) { attributes, _, stop in
            let blocks = (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks ?? []
            if attributes[.attachment] != nil || blocks.count > 1 || (blocks.first.map { !($0 is NSTextTableBlock) } ?? false) {
                supported = false
                stop.pointee = true
            }
        }
        guard supported else { return nil }
        let ns = text.string as NSString
        var paragraphs: [Paragraph] = []
        var shapes: [CellShape: Int] = [:]
        var start = 0
        while start <= ns.length {
            var end = start
            while end < ns.length, ns.character(at: end) != 0x0A { end += 1 }
            let range = NSRange(location: start, length: end - start)
            let at = min(start, max(ns.length - 1, 0))
            let style = (text.length > 0 ? text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle : nil)
                ?? NSParagraphStyle.default
            // The newline counts for the line's height like any character (its font), as in TextKit.
            let measured = NSRange(location: start, length: min(end + 1, ns.length) - start)
            var fonts: [(NSRange, NSFont)] = []
            if measured.length > 0 {
                text.enumerateAttribute(.font, in: measured) { value, r, _ in
                    fonts.append((r, (value as? NSFont) ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)))
                }
            } else if text.length > 0, let font = text.attribute(.font, at: at, effectiveRange: nil) as? NSFont {
                fonts.append((NSRange(location: start, length: 0), font))
            }
            let typesetter = range.length > 0 ? CTTypesetterCreateWithAttributedString(display(text.attributedSubstring(from: range), links)) : nil
            let cell = style.textBlocks.first as? NSTextTableBlock
            var shape = -1
            if let cell {
                let key = CellShape(cell)
                if let known = shapes[key] { shape = known } else { shape = shapes.count; shapes[key] = shape }
            }
            paragraphs.append(Paragraph(range: range, typesetter: typesetter, style: style, fonts: fonts, cell: cell, shape: shape))
            if end >= ns.length { break }
            start = end + 1
        }
        return ReplyFastText(text: text, paragraphs: paragraphs)
    }

    /// The text as drawn: links with the text view's link attributes. (Core Text puts their underline a point lower than
    /// TextKit, the one difference from the text view's drawing.)
    private static func display(_ text: NSAttributedString, _ links: [NSAttributedString.Key: Any]) -> NSAttributedString {
        guard !links.isEmpty else { return text }
        let out = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { out.addAttributes(links, range: range) }
        }
        return out
    }

    /// TextKit's line metrics for a font: its ascender and descender, each rounded.
    private static var metrics: [String: (ascent: CGFloat, descent: CGFloat)] = [:]
    private static func metrics(_ font: NSFont) -> (ascent: CGFloat, descent: CGFloat) {
        let key = "\(font.fontName)|\(font.pointSize)"
        if let m = metrics[key] { return m }
        let layout = NSLayoutManager()
        let ascent = layout.defaultBaselineOffset(for: font)
        let m = (ascent, layout.defaultLineHeight(for: font) - ascent)
        metrics[key] = m
        return m
    }

    /// The lines at `width` (the text container's width; no line fragment padding).
    func lines(width: CGFloat) -> [Line] {
        if let laidOut, laidOut.width == width { return laidOut.lines }
        var lines: [Line] = []
        var y: CGFloat = 0, bottom: CGFloat = 0
        var index = 0
        while index < paragraphs.count {
            if let table = paragraphs[index].cell?.table {
                // A table: its paragraphs one per cell, row by row.
                var end = index
                while end < paragraphs.count, paragraphs[end].cell?.table === table { end += 1 }
                y = layTable(table, index..<end, top: y, width: width, into: &lines)
                bottom = y  // ending the text, its last row's padding counts
                index = end
                continue
            }
            layParagraph(index, x: 0, width: width, y: &y, into: &lines)
            bottom = lines.last.map { $0.usedTop + $0.usedHeight } ?? 0
            index += 1
        }
        let height = bottom
        laidOut = (width, lines, height)
        return lines
    }

    /// Lays out one paragraph's lines from `y` (moved past them), its text starting at `x` in a column `width` wide.
    private func layParagraph(_ index: Int, x: CGFloat, width: CGFloat, y: inout CGFloat, into lines: inout [Line]) {
        let p = paragraphs[index]
        let lastParagraph = index == paragraphs.count - 1
        var start = 0
        var first = true
        repeat {
            let indent = first ? p.style.firstLineHeadIndent : p.style.headIndent
            let tail = p.style.tailIndent
            let right = tail > 0 ? tail : width + tail
            let available = max(right - indent, 1)
            let count = p.typesetter.map { breakLine($0, p.range, start, available) } ?? 0
            let lineRange = NSRange(location: p.range.location + start, length: count)
            let line = p.typesetter.map { CTTypesetterCreateLine($0, CFRange(location: start, length: count)) }
            // The line's height from every font on it (with the newline's, on a paragraph's last line).
            let isLast = start + count >= p.range.length
            let measured = NSRange(location: lineRange.location, length: count + (isLast && !lastParagraph ? 1 : 0))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            for (r, font) in p.fonts where NSIntersectionRange(r, measured).length > 0 || (measured.length == 0 && r.location == measured.location) {
                let m = Self.metrics(font)
                ascent = max(ascent, m.ascent)
                descent = max(descent, m.descent)
            }
            // A minimum line height (table cells) adds its room above the text.
            let natural = ascent + descent
            let lineHeight = max(natural, p.style.minimumLineHeight)
            ascent += lineHeight - natural
            let lastLineOfText = isLast && lastParagraph
            let spacing = lastLineOfText ? 0 : p.style.lineSpacing
            let before = first && index > 0 ? p.style.paragraphSpacingBefore : 0  // none at the text's top
            let after = isLast && !lastLineOfText ? p.style.paragraphSpacing : 0
            let used = lineHeight + spacing
            lines.append(Line(range: lineRange, line: line, x: x + indent, top: y, height: before + used + after,
                              usedTop: y + before, usedHeight: used, baseline: y + before + ascent))
            y += before + used + after
            start += count
            first = false
        } while start < p.range.length
    }

    /// Lays out a table's cells where TextKit puts them. `NSTextTable` gives each cell's width and the room its
    /// padding and borders take (`rect(for:layoutAt:…)`, `boundsRect(for:contentRect:…)`); where cells go it only
    /// knows while TextKit lays the table out, so that's done here: each cell from where the one before it ends, each
    /// row from the bottom of the row above (the first from where the table puts it), as tall as its tallest cell.
    /// Returns the table's bottom.
    private func layTable(_ table: NSTextTable, _ range: Range<Int>, top: CGFloat, width: CGFloat, into lines: inout [Line]) -> CGFloat {
        let container = tableContainer
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let ns = chars
        let area = NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude)
        var rowTop: CGFloat?
        var placed: [Int: (content: NSRect, empty: NSRect)] = [:]  // by cell shape
        var index = range.lowerBound
        while index < range.upperBound {
            let row = paragraphs[index].cell!.startingRow
            var rowBottom: CGFloat = 0
            var x: CGFloat?
            while index < range.upperBound, let cell = paragraphs[index].cell, cell.startingRow == row {
                let p = paragraphs[index]
                let chars = NSRange(location: p.range.location,
                                    length: p.range.length + (NSMaxRange(p.range) < ns.length ? 1 : 0))
                // The cell laid out from the origin: its content rect inside its bounds.
                let content: NSRect, empty: NSRect
                if let known = placed[p.shape] {
                    (content, empty) = known
                } else {
                    content = table.rect(for: cell, layoutAt: .zero, in: area, textContainer: container, characterRange: chars)
                    empty = table.boundsRect(for: cell, contentRect: NSRect(origin: content.origin, size: NSSize(width: content.width, height: 0)),
                                             in: area, textContainer: container, characterRange: chars)
                    placed[p.shape] = (content, empty)
                }
                let left = x ?? empty.minX
                let cellTop = rowTop ?? (top + empty.minY)
                let contentX = left + content.minX - empty.minX, contentY = cellTop + content.minY - empty.minY
                var y = contentY
                layParagraph(index, x: contentX, width: content.width, y: &y, into: &lines)
                // Its height from its own padding and border (half of it when the table collapses borders): the
                // table's bounds keep a row's height from any width they were asked about before.
                let border = cell.width(for: .border, edge: .maxY) * (table.collapsesBorders ? 0.5 : 1)
                let bottom = cell.width(for: .padding, edge: .maxY) + border
                rowBottom = max(rowBottom, y + bottom)
                x = left + empty.width
                index += 1
            }
            rowTop = rowBottom
        }
        return rowTop ?? top
    }

    /// How many characters of the paragraph from `start` go on a line `available` wide, where TextKit breaks it: as
    /// many as fit, then back to the last place the text allows a break (`lineBreak(before:)`, TextKit's own rule:
    /// Core Text's suggestion breaks before "/" or "," after a space, TextKit doesn't), spaces at the end left to hang
    /// past the edge; a word longer than the line breaks where it stops fitting.
    private func breakLine(_ ts: CTTypesetter, _ paragraph: NSRange, _ start: Int, _ available: CGFloat) -> Int {
        let remaining = paragraph.length - start
        // A line exactly as wide as the room fits, in TextKit (Core Text needs a hair more).
        var fit = CTTypesetterSuggestClusterBreak(ts, start, Double(available) + 0.001)
        if fit <= 0 { fit = 1 }
        if fit >= remaining { return remaining }
        let ns = chars
        var end = start + fit  // from the paragraph's start
        while end < paragraph.length, Self.hangs(ns.character(at: paragraph.location + end)) { end += 1 }
        if end >= paragraph.length { return remaining }
        // `lineBreak(before:)` gives the last place before the index where the text may break: one past, so a break
        // right after the spaces counts. With none after the line's start, the line breaks where the text stopped
        // fitting (its spaces still on it), as TextKit does.
        let lineStart = paragraph.location + start
        let breakAt = text.lineBreak(before: paragraph.location + end + 1,
                                     within: NSRange(location: lineStart, length: paragraph.length - start))
        return breakAt != NSNotFound && breakAt > lineStart ? breakAt - lineStart : end - start
    }

    /// Spaces a line may end with past its edge: every breaking space (the thin spaces around inline code too), not
    /// the no-break ones.
    private static func hangs(_ c: unichar) -> Bool {
        c == 0x20 || c == 0x09 || (0x2000...0x200A).contains(c) && c != 0x2007 || c == 0x205F || c == 0x3000
    }

    /// The text's height at `width`, as `ReplyTextCache.height` measures it with TextKit.
    func height(width: CGFloat) -> CGFloat {
        _ = lines(width: width)
        return ceil(laidOut?.height ?? 0)
    }
}

// MARK: Drawing

extension ReplyFastText {
    /// The lines of `chars`, and where on each its characters start and end (`x0`, `x1`, in the container).
    private func spans(_ chars: NSRange, in lines: [Line]) -> [(line: Line, x0: CGFloat, x1: CGFloat)] {
        var out: [(Line, CGFloat, CGFloat)] = []
        for line in lines[firstLine(at: chars.location, in: lines)...] {
            let part = NSIntersectionRange(line.range, chars)
            guard part.length > 0 || (chars.length == 0 && line.range.location == chars.location) else {
                if line.range.location > NSMaxRange(chars) { break }
                continue
            }
            guard let ct = line.line else { out.append((line, line.x, line.x)); continue }
            let base = paragraphStart(of: line)
            if let e = glyphExtent(ct, part, base: base) {
                out.append((line, line.x + e.x0, line.x + e.x1))
            } else {
                let x = CTLineGetOffsetForStringIndex(ct, part.location - base, nil)
                out.append((line, line.x + x, line.x + x))
            }
        }
        return out
    }

    /// Where the glyphs of the characters `range` (in the text) start and end on `line`, whose paragraph starts at
    /// `base`: from each glyph's position and advance. (`CTLineGetOffsetForStringIndex` walks the line's clusters at
    /// every call, which was most of a long reply's drawing, and puts a zero-width space that ends a line, which has no
    /// glyph, at 0.) Nil when they have no glyph.
    private func glyphExtent(_ line: CTLine, _ range: NSRange, base: Int) -> (x0: CGFloat, x1: CGFloat)? {
        let lo = range.location - base, hi = NSMaxRange(range) - base
        var x0 = CGFloat.greatestFiniteMagnitude, x1 = -CGFloat.greatestFiniteMagnitude
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let runRange = CTRunGetStringRange(run)
            guard runRange.location < hi, runRange.location + runRange.length > lo else { continue }
            let count = CTRunGetGlyphCount(run)
            var indices = [CFIndex](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
            for g in 0..<count where indices[g] >= lo && indices[g] < hi {
                x0 = min(x0, positions[g].x)
                x1 = max(x1, positions[g].x + advances[g].width)
            }
        }
        return x0 <= x1 ? (x0, x1) : nil
    }

    private func paragraphStart(of line: Line) -> Int {
        // Lines keep their paragraph's typesetter indexes: the paragraph holding the line's first character.
        var lo = 0, hi = paragraphs.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if paragraphs[mid].range.location <= line.range.location { lo = mid } else { hi = mid - 1 }
        }
        return paragraphs[lo].range.location
    }

    /// The top and bottom of the lines `chars` is on (their used rects), as `ReplyLayoutManager.blockRect` takes them.
    private func extent(_ chars: NSRange, in lines: [Line]) -> (top: CGFloat, bottom: CGFloat)? {
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        for line in lines[firstLine(at: chars.location, in: lines)...] {
            if line.range.location > NSMaxRange(chars) { break }
            guard NSIntersectionRange(line.range, chars).length > 0
                || (line.range.length == 0 && NSLocationInRange(line.range.location, chars)) else { continue }
            top = min(top, line.usedTop)
            bottom = max(bottom, line.usedTop + line.usedHeight)
        }
        return top <= bottom ? (top, bottom) : nil
    }

    /// The first line that can hold `location`: the line it's on, or the line ending where it is. Lines are in the
    /// text's order (a table's cell by cell).
    private func firstLine(at location: Int, in lines: [Line]) -> Int {
        guard !lines.isEmpty else { return 0 }
        var lo = 0, hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].range.location <= location { lo = mid } else { hi = mid - 1 }
        }
        while lo > 0, NSMaxRange(lines[lo - 1].range) >= location { lo -= 1 }  // one that ends at it, or empty ones
        return lo
    }

    /// Draws the text `width` wide, the way `ReplyNSTextView` with `ReplyLayoutManager` draws it: cards, chips, bars,
    /// rules and list markers under the glyphs. `dirty` limits the lines drawn.
    func draw(width: CGFloat, dirty: NSRect, style: ReplyTextStyle) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lines = self.lines(width: width)
        // (Table cells draw no borders: the text view's TextKit doesn't draw the rows' hairlines either.)
        let visible = lines.filter { $0.top < dirty.maxY && $0.top + $0.height > dirty.minY }
        guard let first = visible.first, let last = visible.last else { return }
        let shown = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location + 1)
            .intersection(NSRange(location: 0, length: text.length)) ?? NSRange(location: 0, length: 0)
        let all = NSRange(location: 0, length: text.length)

        text.enumerateAttribute(.replyCodeBlock, in: shown) { value, clipped, _ in
            guard let label = value as? String else { return }
            var range = clipped
            _ = text.attribute(.replyCodeBlock, at: clipped.location, longestEffectiveRange: &range, in: all)
            guard let e = extent(range, in: lines) else { return }
            let font = ReplyTextBuilder.labelFont(style)
            let room = label.isEmpty ? 0 : ceil(font.boundingRectForFont.height) + style.gap
            let rect = NSRect(x: 0, y: e.top - style.cardPadding - room, width: width,
                              height: e.bottom - e.top + 2 * style.cardPadding + room)
            style.wash(0.05).setFill()
            NSBezierPath(roundedRect: rect, xRadius: style.cardRadius, yRadius: style.cardRadius).fill()
            if !label.isEmpty {
                DrawnText.draw(label, font: font, color: style.tertiaryColor,
                               at: NSPoint(x: rect.minX + style.cardPadding, y: rect.minY + style.cardPadding))
            }
        }
        text.enumerateAttribute(.replyQuote, in: shown) { value, range, _ in
            guard value != nil, let e = extent(range, in: lines) else { return }
            style.wash(0.18).setFill()
            NSRect(x: 0, y: e.top, width: 3, height: e.bottom - e.top).fill()  // the SwiftUI quote bar's width
        }
        text.enumerateAttribute(.replyRule, in: shown) { value, range, _ in
            guard value != nil, let e = extent(range, in: lines) else { return }
            style.tertiaryColor.setFill()
            NSRect(x: 0, y: ((e.top + e.bottom) / 2).rounded(), width: width, height: 1).fill()
        }
        let ns = chars
        let trailing: Set<unichar> = [0x0A, 0x2028, 0x200B, 0x20, 0x09]
        text.enumerateAttribute(.replyInlineCode, in: shown) { value, range, _ in
            guard value != nil, let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            style.wash(0.1).setFill()
            for span in spans(range, in: lines) {
                // Around its glyphs only, like `glyphRects(_:trimmingSpaces:)`: spaces where the line wraps left out.
                var end = min(NSMaxRange(range), NSMaxRange(span.line.range))
                let start = max(range.location, span.line.range.location)
                while end > start, trailing.contains(ns.character(at: end - 1)) { end -= 1 }
                guard end > start, let ct = span.line.line,
                      let e = glyphExtent(ct, NSRange(location: start, length: end - start), base: paragraphStart(of: span.line)) else { continue }
                let x1 = span.line.x + e.x1
                let p = InlineCodeRenderer.padding
                let chip = NSRect(x: span.x0 - p.width, y: span.line.baseline - font.ascender - p.height,
                                  width: x1 - span.x0 + 2 * p.width, height: font.ascender - font.descender + 2 * p.height)
                NSBezierPath(roundedRect: chip, xRadius: style.chipRadius, yRadius: style.chipRadius).fill()
            }
        }
        text.enumerateAttribute(.replyListMarker, in: shown) { value, range, _ in
            guard let marker = value as? String, let p = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let textFont = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
                  let line = lines[firstLine(at: range.location, in: lines)...].first(where: {
                      NSLocationInRange(range.location, $0.range) || $0.range.location == range.location }) else { return }
            let baseline = line.baseline
            let gutter = p.firstLineHeadIndent - style.listIndent
            if marker == "•" {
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
            let font = ReplyTextBuilder.markerFont(style)
            let drawn = DrawnText.line(marker, font: font, color: marker.hasSuffix(".") ? style.bodyColor : style.secondaryColor)
            let x = marker.hasSuffix(".") ? p.firstLineHeadIndent - style.gap - drawn.width : gutter + style.gap
            DrawnText.draw(drawn, at: NSPoint(x: x, y: baseline - font.ascender))
        }

        // The glyphs, line by line, upright in the flipped view.
        let matrix = context.textMatrix
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for line in visible {
            guard let ct = line.line else { continue }
            context.textPosition = CGPoint(x: line.x, y: line.baseline)
            CTLineDraw(ct, context)
        }
        context.textMatrix = matrix
    }
}
