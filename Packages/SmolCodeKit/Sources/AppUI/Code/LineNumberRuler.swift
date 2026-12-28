import AppKit
import Layouts

/// Line numbers beside a text view: the first line fragment of each line gets its number, right-aligned,
/// tertiary. Only the visible lines are drawn. With `onAdd`, the line under the pointer (in the text or the
/// gutter) gets a + before its number, and clicking its gutter calls `onAdd` with the line (1-based).
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    /// The (code) theme the view is drawn in, for the numbers' color.
    var theme = Theme.current
    /// Where the lines are, which of the file's they show, and the room around them.
    weak var room: CodeLineRoom?
    private var index: CodeLines { room?.index ?? CodeLines() }
    private var folded: FoldedText? { room?.text.folded }
    /// Draws behind the numbers of these lines (the diff's washes).
    var drawExtras: ((ClosedRange<Int>) -> Void)?
    /// The fold bar at a point of the text view (with the ruler's x when it's in the gutter), as the pointer moves
    /// over it, and when it's clicked.
    var foldAt: ((NSPoint, CGFloat?) -> FoldHit?)?
    var onFoldHover: ((FoldHit?) -> Void)?
    var onFoldClick: ((FoldHit) -> Void)?
    /// What clicking the fold arrow under the pointer does.
    var foldHelp: String? {
        didSet { if foldHelp != oldValue { updateToolTip() } }
    }
    var onAdd: ((Int) -> Void)? {
        didSet { if (onAdd == nil) != (oldValue == nil) { updateThickness() } }
    }
    /// The line (0-based) under the pointer, while `onAdd` is set.
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            updateToolTip()
            needsDisplay = true
        }
    }

    private func updateToolTip() {
        toolTip = foldHelp ?? (hovered == nil ? nil : "Add comment")
    }
    /// The + column before the numbers.
    private static let addWidth: CGFloat = 18  // raw: a 14 pt symbol and its margin

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        clipsToBounds = true  // its edge line would otherwise run up over the tabs
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                                                       .activeInActiveApp, .inVisibleRect],
                                                owner: self))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp,
                                                              .inVisibleRect], owner: self))
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func boundsChanged() { needsDisplay = true }

    func textChanged() {
        hovered = nil
        updateThickness()
    }

    private func updateThickness() {
        let digits = max(2, String(folded?.lineCount ?? index.starts.count).count)
        ruleThickness = ceil(CGFloat(digits) * CodeTextView.charWidth + 2 * CodeTextView.gutterMargin
                             + (onAdd == nil ? 0 : Self.addWidth))
        needsDisplay = true
    }

    // MARK: Hover and +

    /// The line whose text is at the pointer's height; nil over a card under a line, or past the text.
    private func line(at event: NSEvent) -> Int? {
        guard onAdd != nil, let textView, let layout = textView.layoutManager, let container = textView.textContainer
        else { return nil }
        let length = (textView.string as NSString).length
        guard length > 0 else { return nil }
        let point = textView.convert(event.locationInWindow, from: nil)
        let y = point.y - textView.textContainerOrigin.y
        guard y >= 0 else { return nil }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        let line = index.line(at: layout.characterIndexForGlyph(at: glyph))
        // Not over the room around the text (cards, removed lines).
        guard let text = room?.lineRect(line) else { return nil }
        return point.y >= text.minY && point.y <= text.maxY ? line : nil
    }

    override func mouseMoved(with event: NSEvent) { track(event) }

    override func mouseEntered(with event: NSEvent) { track(event) }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        if overFold { NSCursor.iBeam.set() }
        overFold = false
        onFoldHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if let hit = foldHit(event) {
            onFoldClick?(hit)
            return
        }
        guard let line = line(at: event) else { return }
        onAdd?(line + 1)
    }

    /// The pointer is over a fold's bar (the cursor is a pointing hand there).
    private var overFold = false

    /// The line under the pointer for its +, or the fold bar under it (the events of the text view's tracking area
    /// come here too).
    private func track(_ event: NSEvent) {
        let hit = foldHit(event)
        onFoldHover?(hit)
        hovered = hit == nil ? line(at: event) : nil
        if hit != nil {
            NSCursor.pointingHand.set()
        } else if overFold {
            // Off the bar: the text's cursor, or the gutter's.
            let inText = convert(event.locationInWindow, from: nil).x > bounds.maxX
            (inText ? NSCursor.iBeam : onAdd != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
        overFold = hit != nil
    }

    private func foldHit(_ event: NSEvent) -> FoldHit? {
        guard let foldAt, let textView else { return nil }
        let inRuler = convert(event.locationInWindow, from: nil)
        let point = textView.convert(event.locationInWindow, from: nil)
        return foldAt(point, bounds.contains(inRuler) ? inRuler.x : nil)
    }

    // MARK: Fold arrows

    /// Where a fold bar's arrows are in the gutter (ruler x, y from the bar's top): centred, side by side.
    func arrowRects(_ arrows: [LineFolds.Arrow], height: CGFloat) -> [(LineFolds.Arrow, NSRect)] {
        let side = Self.arrowSide
        let total = CGFloat(arrows.count) * side
        var x = (ruleThickness - total) / 2
        return arrows.map { arrow in
            defer { x += side }
            return (arrow, NSRect(x: x, y: (height - side) / 2, width: side, height: side))
        }
    }

    /// Draws a fold's arrow: secondary, primary under the pointer.
    func drawArrow(_ arrow: LineFolds.Arrow, in rect: NSRect, hovered: Bool) {
        let color = ThemeText.color(hovered ? .primary : .secondary, in: theme)
        guard let image = NSImage(systemSymbolName: arrow.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize - 1, weight: .semibold)
                .applying(.init(paletteColors: [color]))) else { return }
        let size = image.size
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// An arrow's square in the gutter.
    private static let arrowSide: CGFloat = 18  // raw: a 10 pt symbol and room to hit it

    override func resetCursorRects() {
        if onAdd != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    nonisolated override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: CodeTextView.font, .foregroundColor: ThemeText.color(.tertiary, in: theme).withAlphaComponent(0.85),
        ]
        let inset = textView.textContainerInset.height
        let index = index, lineStarts = index.starts, folded = folded
        var line = index.line(at: characters.location)
        if let drawExtras, line < lineStarts.count {
            var last = index.line(at: max(characters.location, NSMaxRange(characters) - 1))
            last = max(line, last)
            drawExtras(line...last)
        }
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(characters) {
            let start = lineStarts[line]
            if start > (textView.string as NSString).length { break }
            if folded != nil, start == (textView.string as NSString).length, start > 0 { break }  // no file line there
            let glyph = layout.glyphIndexForCharacter(at: min(start, max(0, (textView.string as NSString).length - 1)))
            var fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            if start == (textView.string as NSString).length { fragment = layout.extraLineFragmentRect }
            let y = convert(NSPoint(x: 0, y: fragment.minY + inset + (line == 0 ? (room?.topRoom ?? 0) : 0)), from: textView).y
            let label = String((folded?.fileLine(line) ?? line) + 1) as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - CodeTextView.gutterMargin - size.width, y: y), withAttributes: attributes)
            if line == hovered, let plus = Self.plus {
                let side = Self.addWidth - CodeTextView.gutterMargin / 2
                plus.draw(in: NSRect(x: CodeTextView.gutterMargin / 2, y: y + (size.height - side) / 2, width: side, height: side))
            }
            line += 1
        }
    }

    /// The gutter's +: the accent circle with a white plus, as in the desktop app.
    private static let plus: NSImage? = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: "Add comment")?
        .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .semibold)
            .applying(.init(paletteColors: [.white, .controlAccentColor])))
}

/// A fold bar under the pointer (ADR 0145) and what clicking there shows: in the gutter, the arrow there.
struct FoldHit: Equatable {
    let fold: Range<Int>
    let arrow: LineFolds.Arrow
    let gutter: Bool
}
