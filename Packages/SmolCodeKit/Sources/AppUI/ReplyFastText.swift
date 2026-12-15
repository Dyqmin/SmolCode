import AppKit
import CoreText

/// A reply's text laid out with Core Text (ADR 0160): each paragraph typeset once and only wrapped again when the
/// width changes. TextKit shapes every paragraph again at each new width, about ten times the work, which a live
/// resize paid on every frame for each reply on screen. Lines land exactly where `ReplyLayoutManager` puts them
/// (same breaks, heights, spacing and baselines; `ReplyFastTextTests` checks it), so a reply doesn't move when TextKit
/// takes over again. Text with a table or an attachment isn't handled (`make` returns nil): TextKit lays it out.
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
    }

    let text: NSAttributedString
    private let paragraphs: [Paragraph]
    private var laidOut: (width: CGFloat, lines: [Line], height: CGFloat)?

    private init(text: NSAttributedString, paragraphs: [Paragraph]) {
        self.text = text
        self.paragraphs = paragraphs
    }

    /// Nil for text this doesn't lay out like TextKit: tables (text blocks), attachments. `links`: what the text view
    /// shows links with (its `linkTextAttributes`), for drawing; it changes nothing in the layout.
    static func make(_ text: NSAttributedString, links: [NSAttributedString.Key: Any] = [:]) -> ReplyFastText? {
        let all = NSRange(location: 0, length: text.length)
        var supported = true
        text.enumerateAttributes(in: all) { attributes, _, stop in
            if attributes[.attachment] != nil || attributes[.replyTable] != nil
                || ((attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.isEmpty == false) {
                supported = false
                stop.pointee = true
            }
        }
        guard supported else { return nil }
        let ns = text.string as NSString
        var paragraphs: [Paragraph] = []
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
            paragraphs.append(Paragraph(range: range, typesetter: typesetter, style: style, fonts: fonts))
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
        var y: CGFloat = 0
        for (index, p) in paragraphs.enumerated() {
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
                let lastLineOfText = isLast && lastParagraph
                let spacing = lastLineOfText ? 0 : p.style.lineSpacing
                let before = first && index > 0 ? p.style.paragraphSpacingBefore : 0  // none at the text's top
                let after = isLast && !lastLineOfText ? p.style.paragraphSpacing : 0
                let used = ascent + descent + spacing
                lines.append(Line(range: lineRange, line: line, x: indent, top: y, height: before + used + after,
                                  usedTop: y + before, usedHeight: used, baseline: y + before + ascent))
                y += before + used + after
                start += count
                first = false
            } while start < p.range.length
        }
        let height = lines.last.map { $0.usedTop + $0.usedHeight } ?? 0
        laidOut = (width, lines, height)
        return lines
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
        let ns = text.string as NSString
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
        for line in lines {
            let part = NSIntersectionRange(line.range, chars)
            guard part.length > 0 || (chars.length == 0 && line.range.location == chars.location) else {
                if line.range.location > NSMaxRange(chars) { break }
                continue
            }
            guard let ct = line.line else { out.append((line, line.x, line.x)); continue }
            let base = paragraphStart(of: line)
            let x0 = CTLineGetOffsetForStringIndex(ct, part.location - base, nil)
            let x1 = CTLineGetOffsetForStringIndex(ct, NSMaxRange(part) - base, nil)
            out.append((line, line.x + x0, line.x + x1))
        }
        return out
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
        for line in lines where NSIntersectionRange(line.range, chars).length > 0
            || (line.range.length == 0 && NSLocationInRange(line.range.location, chars)) {
            top = min(top, line.usedTop)
            bottom = max(bottom, line.usedTop + line.usedHeight)
        }
        return top <= bottom ? (top, bottom) : nil
    }

    /// Draws the text `width` wide, the way `ReplyNSTextView` with `ReplyLayoutManager` draws it: cards, chips, bars,
    /// rules and list markers under the glyphs. `dirty` limits the lines drawn.
    func draw(width: CGFloat, dirty: NSRect, style: ReplyTextStyle) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lines = self.lines(width: width)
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
        let ns = text.string as NSString
        let trailing: Set<unichar> = [0x0A, 0x2028, 0x200B, 0x20, 0x09]
        text.enumerateAttribute(.replyInlineCode, in: shown) { value, range, _ in
            guard value != nil, let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            style.wash(0.1).setFill()
            for span in spans(range, in: lines) {
                // Around its glyphs only, like `glyphRects(_:trimmingSpaces:)`: spaces where the line wraps left out.
                var end = min(NSMaxRange(range), NSMaxRange(span.line.range))
                let start = max(range.location, span.line.range.location)
                while end > start, trailing.contains(ns.character(at: end - 1)) { end -= 1 }
                guard end > start, let ct = span.line.line else { continue }
                let base = paragraphStart(of: span.line)
                let x1 = span.line.x + CTLineGetOffsetForStringIndex(ct, end - base, nil)
                let p = InlineCodeRenderer.padding
                let chip = NSRect(x: span.x0 - p.width, y: span.line.baseline - font.ascender - p.height,
                                  width: x1 - span.x0 + 2 * p.width, height: font.ascender - font.descender + 2 * p.height)
                NSBezierPath(roundedRect: chip, xRadius: style.chipRadius, yRadius: style.chipRadius).fill()
            }
        }
        text.enumerateAttribute(.replyListMarker, in: shown) { value, range, _ in
            guard let marker = value as? String, let p = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let textFont = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont,
                  let line = lines.first(where: { NSLocationInRange(range.location, $0.range) || $0.range.location == range.location }) else { return }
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
