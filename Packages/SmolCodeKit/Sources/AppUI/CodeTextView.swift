import AppKit
import Highlighting
import Layouts
import SwiftUI

/// The Files panel's code viewer (ADR 0112): a read-only, selectable AppKit text view with line numbers in a
/// ruler, wrapped lines (not in a file with a line over `Highlighter.maxLineLength`: it scrolls sideways, ADR 0140)
/// and the find bar (⌘F). The text shows plain at once; `spans` color it when highlighting
/// finishes, at draw time (`SpanColors`: the text storage holds no attribute per span). TextKit 1 with non-contiguous
/// layout, so a long file lays out only what's on screen.
/// With `onAddComment`, hovering a line shows + in the gutter and the right-click menu has Add Comment for the
/// selected lines (ADRs 0114, 0116); `cards` are SwiftUI views shown under
/// their lines, pushing the lines after them down (paragraph spacing on the line, the view laid over the gap).
struct CodeTextView: NSViewRepresentable {
    /// What's shown; a new `id` or `version` replaces the text, the same keeps the scroll position.
    let id: String
    let version: Int
    let text: String
    let spans: PackedSpans?
    var cards: [LineCard] = []
    /// Scrolls to this line (1-based) once it's shown; a new token scrolls again.
    var reveal: (line: Int, token: Int)? = nil
    /// The gutter's + on a hovered line, and Add Comment on a selection; nil hides them. Gets the lines, 1-based.
    var onAddComment: ((ClosedRange<Int>) -> Void)? = nil
    /// Attach as Context on a selection (ADR 0117): its lines and its text.
    var onAttach: ((ClosedRange<Int>, String) -> Void)? = nil
    /// Matches washed in the text (Find in Files' preview, ADR 0118); the current one stronger.
    var marks: [TextMark] = []

    static var font: NSFont { DiffLineCell.font }

    /// Code's own color, before highlighting: the (code) theme's reply body in ink, like an editor's foreground;
    /// the label color on the system surface.
    @MainActor static func textColor(_ theme: Theme) -> NSColor {
        theme.surface == .ink ? NSColor(hex: theme.palette.body) : .labelColor
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.delegate = context.coordinator
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = Self.textColor(context.environment.theme)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let theme = context.environment.theme
        textView.textContainerInset = NSSize(width: theme.spacing.s, height: theme.spacing.m)
        textView.setAccessibilityLabel("File contents")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        let ruler = LineNumberRuler(textView: textView, scrollView: scroll)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.textView = textView
        context.coordinator.ruler = ruler
        textView.delegate = context.coordinator
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.widthChanged),
                                               name: NSView.frameDidChangeNotification, object: textView)
        // Unwrapped, the cards follow the visible width, not the text's.
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.widthChanged),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.theme = context.environment.theme
        coordinator.ruler?.theme = context.environment.theme
        // The code theme's tone may differ from the window's (ADR 0126): system and syntax colors resolve in it.
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        if let text = coordinator.textView {
            let color = CodeTextView.textColor(context.environment.theme)
            if text.textColor != color { text.textColor = color }
        }
        coordinator.ruler?.onAdd = onAddComment.map { add in { line in add(line...line) } }
        coordinator.onAddComment = onAddComment
        coordinator.onAttach = onAttach
        coordinator.show(id: id, version: version, text: text, spans: spans)
        coordinator.setCards(cards)
        coordinator.setMarks(marks)
        if let reveal { coordinator.reveal(line: reveal.line, token: reveal.token) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSLayoutManagerDelegate {
        weak var textView: NSTextView?
        weak var ruler: LineNumberRuler?
        var theme = Theme.current
        var onAddComment: ((ClosedRange<Int>) -> Void)?
        var onAttach: ((ClosedRange<Int>, String) -> Void)?

        /// First in the right-click menu: Attach as Context (with a selection) and Add Comment, on the selected
        /// lines or the clicked one without a selection.
        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard let ruler, onAddComment != nil || onAttach != nil else { return menu }
            let selection = view.selectedRange()
            let lines = selection.length > 0 ? ruler.lines(of: selection)
                : ruler.lines(of: NSRange(location: min(charIndex, max(0, (view.string as NSString).length - 1)), length: 0))
            var items: [NSMenuItem] = []
            if let onAttach, selection.length > 0 {
                let text = (view.string as NSString).substring(with: selection)
                items.append(ClosureMenuItem(title: "Attach as Context") { onAttach(lines, text) })
            }
            if let onAddComment {
                let title = lines.count > 1 ? "Add Comment on Lines \(lines.lowerBound)–\(lines.upperBound)" : "Add Comment"
                items.append(ClosureMenuItem(title: title) { onAddComment(lines) })
            }
            for (i, item) in (items + [.separator()]).enumerated() { menu.insertItem(item, at: i) }
            return menu
        }
        private var shown: (id: String, version: Int)?
        private var colored = false
        /// The shown text's syntax colours, read while drawing.
        private var colors: SpanColors?

        /// Colours the text being drawn from its spans: temporary attributes worked out at draw time, so a long
        /// file costs no attribute run per span (a 900 KB file has ~100,000) and showing it adds none. A mark's
        /// text colour wins.
        func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                           forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                           effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
            guard let colors else { return attrs }
            let (color, range) = colors.run(at: charIndex, length: layoutManager.textStorage?.length ?? 0)
            if let effectiveCharRange {
                let narrowed = NSIntersectionRange(effectiveCharRange.pointee, range)
                if narrowed.length > 0 { effectiveCharRange.pointee = narrowed }
            }
            guard let color, attrs[.foregroundColor] == nil else { return attrs }
            var colored = attrs
            colored[.foregroundColor] = color
            return colored
        }

        // MARK: Marks

        /// The marks applied, and to which text; temporary attributes, so the text and its colours stay as they are.
        private var marked: (marks: [TextMark], id: String, version: Int)?

        func setMarks(_ marks: [TextMark]) {
            guard let textView, let layout = textView.layoutManager, let ruler, let shown,
                  marked.map({ $0.marks != marks || $0.id != shown.id || $0.version != shown.version }) ?? !marks.isEmpty
            else { return }
            marked = (marks, shown.id, shown.version)
            let length = (textView.string as NSString).length
            for key in [NSAttributedString.Key.backgroundColor, .foregroundColor] {
                layout.removeTemporaryAttribute(key, forCharacterRange: NSRange(location: 0, length: length))
            }
            for mark in marks {
                guard let line = ruler.paragraphRange(mark.line - 1, length: length) else { continue }
                let lower = line.location + mark.range.lowerBound
                let upper = min(NSMaxRange(line), line.location + mark.range.upperBound)
                guard lower < upper else { continue }
                let color = NSColor.findHighlightColor.withAlphaComponent(mark.current ? 0.55 : 0.25)
                // In the text colour: a syntax colour on the wash can be unreadable.
                layout.addTemporaryAttributes([.backgroundColor: color, .foregroundColor: NSColor.labelColor],
                                              forCharacterRange: NSRange(location: lower, length: upper - lower))
            }
        }

        // MARK: Cards under lines

        private final class Host {
            let controller: NSHostingController<AnyView>
            var line: Int
            var height: CGFloat = 0
            init(controller: NSHostingController<AnyView>, line: Int) {
                self.controller = controller
                self.line = line
            }
        }

        private var cards: [LineCard] = []
        private var hosts: [String: Host] = [:]
        /// Lines (0-based) given paragraph spacing for cards, and how much.
        private var spaced: [Int: CGFloat] = [:]
        private var width: CGFloat = 0
        private var revealed: Int?

        /// The space between a line and its card, and between cards.
        private var gap: CGFloat { theme.spacing.xs }

        private var cardWidth: CGFloat {
            guard let textView, let container = textView.textContainer else { return 0 }
            let width = container.widthTracksTextView ? container.size.width
                : (textView.enclosingScrollView?.contentSize.width ?? 0) - 2 * textView.textContainerInset.width
            return max(0, width - 2 * container.lineFragmentPadding)
        }

        func setCards(_ cards: [LineCard]) {
            guard let textView else { return }
            self.cards = cards
            var kept = Set<String>()
            for card in cards {
                kept.insert(card.id)
                let host = hosts[card.id] ?? {
                    let controller = NSHostingController(rootView: AnyView(EmptyView()))
                    controller.sizingOptions = []
                    controller.view.frame = NSRect(x: 0, y: 0, width: cardWidth, height: 1)
                    textView.addSubview(controller.view)
                    let host = Host(controller: controller, line: card.line)
                    hosts[card.id] = host
                    return host
                }()
                host.line = card.line
                host.controller.rootView = wrap(card)
            }
            for (id, host) in hosts where !kept.contains(id) {
                host.controller.view.removeFromSuperview()
                hosts[id] = nil
            }
            layoutCards()
        }

        private func wrap(_ card: LineCard) -> AnyView {
            let id = card.id
            return AnyView(card.view
                .environment(\.theme, theme)
                .frame(width: cardWidth)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    self?.heightChanged(id, height)
                })
        }

        private func heightChanged(_ id: String, _ height: CGFloat) {
            guard let host = hosts[id], abs(host.height - height) > 0.5 else { return }
            host.height = height
            layoutCards()
        }

        @objc func widthChanged() {
            guard cardWidth != width else { return }
            width = cardWidth
            setCards(cards)
        }

        /// Gives each line with cards the room for them (paragraph spacing) and lays the cards over it.
        private func layoutCards() {
            guard let textView, let storage = textView.textStorage, let layout = textView.layoutManager,
                  let ruler else { return }
            var wanted: [Int: CGFloat] = [:]
            for card in cards {
                guard let host = hosts[card.id], host.height > 0 else { continue }
                wanted[card.line - 1, default: gap] += host.height + gap
            }
            if wanted != spaced {
                storage.beginEditing()
                for line in spaced.keys where wanted[line] == nil {
                    if let range = ruler.paragraphRange(line, length: storage.length) {
                        storage.removeAttribute(.paragraphStyle, range: range)
                    }
                }
                for (line, space) in wanted where spaced[line] != space {
                    guard let range = ruler.paragraphRange(line, length: storage.length) else { continue }
                    let style = NSMutableParagraphStyle()
                    style.paragraphSpacing = space
                    storage.addAttribute(.paragraphStyle, value: style, range: range)
                }
                storage.endEditing()
                spaced = wanted
            }
            let origin = textView.textContainerOrigin
            let padding = textView.textContainer?.lineFragmentPadding ?? 0
            var next: [Int: CGFloat] = [:]
            for card in cards {
                guard let host = hosts[card.id] else { continue }
                let line = card.line - 1
                guard let range = ruler.paragraphRange(line, length: storage.length), range.length > 0 || storage.length == 0 else {
                    host.controller.view.isHidden = true
                    continue
                }
                let y = next[line] ?? {
                    let glyph = layout.glyphIndexForCharacter(at: max(range.location, NSMaxRange(range) - 1))
                    return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxY + origin.y + gap
                }()
                host.controller.view.isHidden = host.height == 0
                host.controller.view.frame = NSRect(x: origin.x + padding, y: y, width: cardWidth, height: max(host.height, 1))
                next[line] = y + host.height + gap
            }
            ruler.needsDisplay = true
        }

        /// Scrolls `line` (1-based) into the middle of the view, once per token, when it's there.
        func reveal(line: Int, token: Int) {
            guard revealed != token, let textView, let storage = textView.textStorage, let layout = textView.layoutManager,
                  let ruler, let range = ruler.paragraphRange(line - 1, length: storage.length), storage.length > 0 else { return }
            revealed = token
            scroll(to: range, token: token, attempts: 20)
        }

        /// Centres `range`'s first line. A view that just appeared (a sheet's preview) may not have its size yet:
        /// the scroll waits for a height, a little at a time, and gives up when another reveal or text came.
        private func scroll(to range: NSRange, token: Int, attempts: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + (attempts == 20 ? 0 : 0.03)) { [weak self] in
                guard let self, self.revealed == token, let textView = self.textView, let layout = textView.layoutManager,
                      let clip = textView.enclosingScrollView?.contentView, range.location < (textView.string as NSString).length
                else { return }
                let visible = clip.bounds.height
                guard visible > 0 && textView.bounds.width > 0 || attempts <= 0 else {
                    self.scroll(to: range, token: token, attempts: attempts - 1)
                    return
                }
                // Non-contiguous layout only estimates where text it hasn't laid out sits: lay out up to the line,
                // or the scroll lands lines away from it.
                layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let y = line.midY + textView.textContainerOrigin.y - visible / 2
                let top = max(0, min(y, textView.bounds.height - visible))
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
                textView.enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }

        /// Wrapping, or one line per line and a horizontal scroller. TextKit 1 lays a paragraph out whole, so a
        /// wrapped 263,000-character line costs ~320 ms on every width change; unwrapped, a width change is free.
        private func setWrapping(_ wraps: Bool) {
            guard let textView, let container = textView.textContainer, let scroll = textView.enclosingScrollView,
                  container.widthTracksTextView != wraps else { return }
            container.widthTracksTextView = wraps
            textView.isHorizontallyResizable = !wraps
            scroll.hasHorizontalScroller = !wraps
            if wraps {
                textView.setFrameSize(NSSize(width: scroll.contentSize.width, height: textView.frame.height))
                container.size = NSSize(width: max(0, scroll.contentSize.width - 2 * textView.textContainerInset.width),
                                        height: CGFloat.greatestFiniteMagnitude)
            } else {
                container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
        }

        func show(id: String, version: Int, text: String, spans: PackedSpans?) {
            guard let textView, let storage = textView.textStorage else { return }
            let sameFile = shown?.id == id
            if shown?.id != id || shown?.version != version {
                let origin = textView.enclosingScrollView?.contentView.bounds.origin
                ruler?.textChanged(text)
                // Before the text goes in, so a long line is never laid out wrapped.
                setWrapping((ruler?.longestLine ?? 0) <= Highlighter.maxLineLength)
                storage.setAttributedString(NSAttributedString(string: text, attributes: [
                    .font: CodeTextView.font, .foregroundColor: CodeTextView.textColor(theme),
                ]))
                shown = (id, version)
                colored = false
                colors = nil
                spaced = [:]  // the new text has no paragraph spacing; the cards get it again
                if !sameFile { revealed = nil }
                layoutCards()
                if sameFile, let origin { textView.enclosingScrollView?.contentView.scroll(to: origin) }
                else { textView.scrollToBeginningOfDocument(nil) }
            }
            if let spans, !colored {
                colored = true
                colors = SpanColors(spans)
                textView.needsDisplay = true  // colours change no layout
            }
        }
    }
}

/// A text's syntax colours, looked up by offset while drawing (`CodeTextView`): the spans stay packed, with a
/// checkpoint every 64 spans, and drawing's in-order lookups continue from the last one.
@MainActor final class SpanColors {
    private let spans: PackedSpans
    private let checkpoints: [PackedSpans.Checkpoint]
    private var roles: [UInt8: NSColor?] = [:]
    /// Where the last lookup's run started reading: the iterator before its span, and the previous span's end.
    private var cursor: (iterator: PackedSpans.Iterator, previousEnd: Int)?

    init(_ spans: PackedSpans) {
        self.spans = spans
        checkpoints = spans.checkpoints(every: 64)
    }

    /// The colour at `offset` and the range it holds over: a span's, or (nil, the text's own colour) the gap
    /// before the next span.
    func run(at offset: Int, length: Int) -> (color: NSColor?, range: NSRange) {
        var iterator: PackedSpans.Iterator
        var previousEnd: Int
        if let cursor, offset >= cursor.previousEnd {
            (iterator, previousEnd) = cursor
        } else {
            // The last checkpoint whose span starts at or before `offset`.
            var (low, high) = (0, checkpoints.count)
            while low < high {
                let mid = (low + high) / 2
                if Int(checkpoints[mid].location) <= offset { low = mid + 1 } else { high = mid }
            }
            if low == 0 {
                (iterator, previousEnd) = (spans.makeIterator(), 0)
            } else {
                (iterator, previousEnd) = (spans.makeIterator(from: checkpoints[low - 1]), Int(checkpoints[low - 1].end))
            }
        }
        while true {
            let before = (iterator, previousEnd)
            guard let (location, spanLength, role) = iterator.nextRaw() else {
                cursor = before
                return (nil, NSRange(location: previousEnd, length: max(0, length - previousEnd)))
            }
            let start = Int(location), end = start + Int(spanLength)
            if offset < start {
                cursor = before
                return (nil, NSRange(location: previousEnd, length: start - previousEnd))
            }
            if offset < end {
                cursor = before
                return (color(role), NSRange(location: start, length: end - start))
            }
            previousEnd = end
        }
    }

    private func color(_ role: UInt8) -> NSColor? {
        if let color = roles[role] { return color }
        let color = SyntaxPalette.nsColor(for: PackedSpans.roleName(role), scope: .code)
        roles[role] = color
        return color
    }
}

/// A run of text washed in a `CodeTextView`: a line (1-based) and UTF-16 offsets in it.
struct TextMark: Equatable {
    var line: Int
    var range: Range<Int>
    var current = false
}

/// A view under a line of a `CodeTextView` (a code comment, or one being written).
struct LineCard {
    let id: String
    /// 1-based.
    let line: Int
    let view: AnyView
}

/// Line numbers beside a text view: the first line fragment of each line gets its number, right-aligned,
/// tertiary. Only the visible lines are drawn. With `onAdd`, the line under the pointer (in the text or the
/// gutter) gets a + before its number, and clicking its gutter calls `onAdd` with the line (1-based).
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    /// The (code) theme the view is drawn in, for the numbers' color.
    var theme = Theme.current
    /// UTF-16 offsets where each line starts.
    private var lineStarts: [Int] = [0]
    /// The longest line's length in UTF-16 units, without its line break (as `Highlighter.maxLineLength` counts).
    private(set) var longestLine = 0
    var onAdd: ((Int) -> Void)? {
        didSet { if (onAdd == nil) != (oldValue == nil) { updateThickness() } }
    }
    /// The line (0-based) under the pointer, while `onAdd` is set.
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            toolTip = hovered == nil ? nil : "Add comment"
            needsDisplay = true
        }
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

    func textChanged(_ text: String) {
        var starts = [0]
        var offset = 0, longest = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A {
                longest = max(longest, offset - 1 - starts[starts.count - 1])
                starts.append(offset)
            }
        }
        lineStarts = starts
        longestLine = max(longest, offset - starts[starts.count - 1])
        hovered = nil
        updateThickness()
    }

    private func updateThickness() {
        let digits = max(2, String(lineStarts.count).count)
        ruleThickness = ceil(CGFloat(digits) * DiffLineCell.charWidth + 2 * DiffLineCell.margin
                             + (onAdd == nil ? 0 : Self.addWidth))
        needsDisplay = true
    }

    /// The lines (1-based) a range of the text touches; a range ending just after a line break stops at that line.
    func lines(of range: NSRange) -> ClosedRange<Int> {
        let first = lineIndex(containing: range.location)
        let last = range.length > 0 ? lineIndex(containing: NSMaxRange(range) - 1) : first
        return (first + 1)...(max(first, last) + 1)
    }

    /// Line `line`'s characters (0-based), its line break included; nil past the end.
    func paragraphRange(_ line: Int, length: Int) -> NSRange? {
        guard line >= 0, line < lineStarts.count, lineStarts[line] <= length else { return nil }
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] : length
        return NSRange(location: lineStarts[line], length: min(end, length) - lineStarts[line])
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
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        guard y >= used.minY, y <= used.maxY else { return nil }
        return lineIndex(containing: layout.characterIndexForGlyph(at: glyph))
    }

    override func mouseMoved(with event: NSEvent) { hovered = line(at: event) }

    override func mouseEntered(with event: NSEvent) { hovered = line(at: event) }

    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func mouseDown(with event: NSEvent) {
        guard let line = line(at: event) else { return }
        onAdd?(line + 1)
    }

    override func resetCursorRects() {
        if onAdd != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: DiffLineCell.font, .foregroundColor: ThemeText.color(.tertiary, in: theme).withAlphaComponent(0.85),
        ]
        let inset = textView.textContainerInset.height
        var line = lineIndex(containing: characters.location)
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(characters) {
            let start = lineStarts[line]
            if start > (textView.string as NSString).length { break }
            let glyph = layout.glyphIndexForCharacter(at: min(start, max(0, (textView.string as NSString).length - 1)))
            var fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            if start == (textView.string as NSString).length { fragment = layout.extraLineFragmentRect }
            let y = convert(NSPoint(x: 0, y: fragment.minY + inset), from: textView).y
            let label = String(line + 1) as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - DiffLineCell.margin - size.width, y: y), withAttributes: attributes)
            if line == hovered, let plus = Self.plus {
                let side = Self.addWidth - DiffLineCell.margin / 2
                plus.draw(in: NSRect(x: DiffLineCell.margin / 2, y: y + (size.height - side) / 2, width: side, height: side))
            }
            line += 1
        }
    }

    /// The gutter's +: the accent circle with a white plus, as in the desktop app.
    private static let plus: NSImage? = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: "Add comment")?
        .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .semibold)
            .applying(.init(paletteColors: [.white, .controlAccentColor])))

    private func lineIndex(containing offset: Int) -> Int {
        var (low, high) = (0, lineStarts.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
