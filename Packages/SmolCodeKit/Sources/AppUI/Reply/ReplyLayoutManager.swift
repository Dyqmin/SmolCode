import AppKit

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
