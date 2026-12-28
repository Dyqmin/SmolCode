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
/// selected lines (ADR 0114); `cards` are SwiftUI views shown under
/// their lines, pushing the lines after them down (room the layout manager's delegate adds under the line, the view
/// laid over it). With `diff` (ADR 0145) added lines are washed green and removed ones drawn on red between the lines,
/// in room above the line they sat before; both are drawn while the text is, for what's on screen only. With `folds`
/// (ADR 0145) only some of the file's lines show (`FoldedText`), the others folded into bars drawn in the room between
/// them; lines (cards, the diff, marks, reveals, the line numbers, what's reported) stay the file's lines.
struct CodeTextView: NSViewRepresentable {
    /// What's shown; a new `id` or `version` replaces the text, the same keeps the line at the top in place.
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
    /// How the text differs from what it's compared with (ADR 0145).
    var diff: LineChanges? = nil
    /// The lines in view (1-based) as it scrolls (Previous / Next Change go from there).
    var onVisibleLines: ((ClosedRange<Int>) -> Void)? = nil
    /// The file's path, for the removed lines' language; `id` when nil.
    var path: String? = nil
    /// The lines shown when some fold (ADR 0145); nil shows them all.
    var folds: LineFolds? = nil
    /// Shows folded lines (0-based): a fold's bar or one of its arrows was clicked.
    var onExpand: ((Range<Int>) -> Void)? = nil

    static let font = NSFont.uiMono(size: 12)  // raw: code's size (visual-design.md)
    /// A character's width in `font`, for the line numbers' column.
    static let charWidth: CGFloat = ("M" as NSString).size(withAttributes: [.font: font]).width
    /// Space either side of the line numbers.
    static let gutterMargin: CGFloat = 12

    /// Code's own color, before highlighting: the (code) theme's reply body in ink, like an editor's foreground;
    /// the label color on the system surface.
    @MainActor static func textColor(_ theme: Theme) -> NSColor {
        theme.surface == .ink ? NSColor(hex: theme.palette.body) : .labelColor
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = CodeLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.delegate = context.coordinator
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let textView = CodeNSTextView(frame: .zero, textContainer: container)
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

        let scroll = PanelScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        let ruler = LineNumberRuler(textView: textView, scrollView: scroll)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.attach(textView, ruler)
        textView.drawExtras = { [weak coordinator = context.coordinator] rect in coordinator?.drawUnderText(in: rect) }
        textView.clickExtras = { [weak coordinator = context.coordinator] point in coordinator?.folds.click(at: point) ?? false }
        textView.copiedText = { [weak coordinator = context.coordinator] range in coordinator?.room.text.fileText(for: range) }
        layout.excluded = { [weak coordinator = context.coordinator] rect in coordinator?.room.drawnFrames(in: rect) ?? [] }
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        ruler.drawExtras = { [weak coordinator = context.coordinator] lines in coordinator?.drawGutter(lines) }
        ruler.foldAt = { [weak coordinator = context.coordinator] point, gutter in coordinator?.folds.hit(at: point, gutter: gutter) }
        ruler.onFoldHover = { [weak coordinator = context.coordinator] hit in coordinator?.folds.hover(hit) }
        ruler.onFoldClick = { [weak coordinator = context.coordinator] hit in coordinator?.folds.expand(hit) }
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
        let room = context.environment.floatingComposerRoom
        if scroll.additionalSafeAreaInsets.bottom != room { scroll.additionalSafeAreaInsets.bottom = room }
        // The code theme's tone may differ from the window's (ADR 0125): system and syntax colors resolve in it.
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        if let text = coordinator.textView {
            let color = CodeTextView.textColor(context.environment.theme)
            if text.textColor != color { text.textColor = color }
        }
        coordinator.ruler?.onAdd = onAddComment.map { add in { [weak coordinator] line in
            let line = (coordinator?.room.text.fileLine(line - 1) ?? line - 1) + 1
            add(line...line)
        } }
        coordinator.onAddComment = onAddComment
        coordinator.onAttach = onAttach
        coordinator.onVisibleLines = onVisibleLines
        coordinator.folds.onExpand = onExpand
        coordinator.show(id: id, version: version, text: text, spans: spans, folds: folds)
        coordinator.diff.set(diff, generation: coordinator.generation, path: path ?? id)
        coordinator.cards.set(cards)
        coordinator.setMarks(marks)
        coordinator.place.restore()
        if let reveal { coordinator.place.reveal(line: reveal.line, token: reveal.token) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSLayoutManagerDelegate {
        weak var textView: NSTextView?
        weak var ruler: LineNumberRuler?
        var theme = Theme.current { didSet { room.theme = theme } }
        var onAddComment: ((ClosedRange<Int>) -> Void)?
        var onAttach: ((ClosedRange<Int>, String) -> Void)?
        var onVisibleLines: ((ClosedRange<Int>) -> Void)?

        let room = CodeLineRoom()
        let place: CodeScrollPlace
        let folds: CodeFoldBars
        let diff: CodeDiffLines
        let cards: CodeLineCards

        private var shown: (id: String, version: Int)?
        private var colored = false
        /// The shown text's syntax colours, read while drawing.
        private var colors: SpanColors?
        /// Bumped whenever the text view's text is replaced (a new text, or other lines folded): what was worked out
        /// for the old one (the diff's blocks, the marks) is worked out again.
        private(set) var generation = 0

        override init() {
            place = CodeScrollPlace(room: room)
            folds = CodeFoldBars(room: room, place: place)
            diff = CodeDiffLines(room: room)
            cards = CodeLineCards(room: room)
        }

        func attach(_ textView: NSTextView, _ ruler: LineNumberRuler) {
            self.textView = textView
            self.ruler = ruler
            room.textView = textView
            room.gutter = ruler
            folds.ruler = ruler
            ruler.room = room
        }

        /// Shows `text` (its shown lines when `folds` folds some). The same file shown again (another version, other
        /// lines folded) keeps its place (`CodeScrollPlace`).
        func show(id: String, version: Int, text: String, spans: PackedSpans?, folds: LineFolds?) {
            guard let textView, let storage = textView.textStorage else { return }
            defer { place.forgetClick() }
            let folds = folds.flatMap { $0.folds.isEmpty ? nil : $0 }
            let sameFile = shown?.id == id
            let newText = !sameFile || shown?.version != version
            let foldsChange = folds != room.text.folds
            if newText || foldsChange {
                place.textWillChange(sameFile: sameFile, foldsChange: foldsChange)
                if newText {
                    colored = false
                    colors = nil
                }
                room.text.show(newText ? text : nil, folds: folds)
                room.index = CodeLines(room.text.shown)
                ruler?.textChanged()
                // Before the text goes in, so a long line is never laid out wrapped.
                setWrapping(room.index.longest <= Highlighter.maxLineLength)
                storage.setAttributedString(NSAttributedString(string: room.text.shown, attributes: [
                    .font: CodeTextView.font, .foregroundColor: CodeTextView.textColor(theme),
                ]))
                shown = (id, version)
                generation += 1
                room.textReplaced()
                self.folds.hover(nil)
                cards.layout()
                if !sameFile { textView.scrollToBeginningOfDocument(nil) }
                DispatchQueue.main.async { [weak self] in self?.scrolled() }  // what's in view once it's laid out
            }
            if let spans, !colored {
                colored = true
                colors = SpanColors(spans)
                textView.needsDisplay = true  // colours change no layout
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

        // MARK: What the views ask

        /// Draws what goes under the text (`CodeNSTextView`).
        func drawUnderText(in rect: NSRect) {
            guard let lines = room.lines(in: rect) else { return }
            folds.draw(lines, in: rect)
            diff.draw(lines, in: rect)
        }

        /// The same washes across the line numbers' gutter, and the folds' arrows.
        func drawGutter(_ lines: ClosedRange<Int>) {
            guard let textView, let ruler else { return }
            func fill(_ rect: NSRect, _ color: NSColor) {
                let y = ruler.convert(NSPoint(x: 0, y: rect.minY), from: textView).y
                color.setFill()
                NSRect(x: 0, y: y, width: ruler.bounds.width, height: rect.height).fill(using: .sourceOver)
            }
            folds.drawGutter(lines, fill: fill)
            diff.drawGutter(lines, fill: fill)
        }

        /// Tells which lines are in view (1-based) as the view scrolls.
        @objc func scrolled() {
            guard let onVisibleLines, let textView, let lines = room.lines(in: textView.visibleRect) else { return }
            onVisibleLines((room.text.fileLine(lines.lowerBound) + 1)...(room.text.fileLine(lines.upperBound) + 1))
        }

        @objc func widthChanged() { cards.widthChanged() }

        /// First in the right-click menu: Attach as Context (with a selection) and Add Comment, on the selected
        /// lines or the clicked one without a selection.
        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard onAddComment != nil || onAttach != nil else { return menu }
            let selection = view.selectedRange()
            let shownLines = room.index.lines(of: selection.length > 0 ? selection
                : NSRange(location: min(charIndex, max(0, (view.string as NSString).length - 1)), length: 0))
            // The file's lines; across a fold, its lines too.
            let lines = (room.text.fileLine(shownLines.lowerBound) + 1)...(room.text.fileLine(shownLines.upperBound) + 1)
            var items: [NSMenuItem] = []
            if let onAttach, selection.length > 0 {
                let text = room.text.fileText(for: selection) ?? (view.string as NSString).substring(with: selection)
                items.append(ClosureMenuItem(title: "Attach as Context") { onAttach(lines, text) })
            }
            if let onAddComment {
                let title = lines.count > 1 ? "Add Comment on Lines \(lines.lowerBound)–\(lines.upperBound)" : "Add Comment"
                items.append(ClosureMenuItem(title: title) { onAddComment(lines) })
            }
            for (i, item) in (items + [.separator()]).enumerated() { menu.insertItem(item, at: i) }
            return menu
        }

        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
            room.grow(lineFragmentRect, used: lineFragmentUsedRect, baselineOffset: baselineOffset,
                      characters: layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil))
        }

        /// Colours the text being drawn from its spans: temporary attributes worked out at draw time, so a long
        /// file costs no attribute run per span (a 900 KB file has ~100,000) and showing it adds none. A mark's
        /// text colour wins.
        func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                           forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                           effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
            guard let colors else { return attrs }
            let color: NSColor?, range: NSRange
            if let folded = room.text.folded, let segment = folded.segment(offset: charIndex) {
                // The spans are the file's: look up the file's offset, and keep the run within the segment.
                let run = colors.run(at: segment.offset + charIndex - segment.shownOffset, length: room.text.fileLength)
                let lower = max(run.range.location, segment.offset)
                let upper = min(NSMaxRange(run.range), segment.offset + segment.length)
                (color, range) = (run.color, NSRange(location: lower - segment.offset + segment.shownOffset, length: max(0, upper - lower)))
            } else {
                (color, range) = colors.run(at: charIndex, length: layoutManager.textStorage?.length ?? 0)
            }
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
        private var marked: (marks: [TextMark], generation: Int)?

        func setMarks(_ marks: [TextMark]) {
            guard let textView, let layout = textView.layoutManager,
                  marked.map({ $0.marks != marks || $0.generation != generation }) ?? !marks.isEmpty
            else { return }
            marked = (marks, generation)
            let length = (textView.string as NSString).length
            for key in [NSAttributedString.Key.backgroundColor, .foregroundColor] {
                layout.removeTemporaryAttribute(key, forCharacterRange: NSRange(location: 0, length: length))
            }
            for mark in marks {
                guard let shownLine = room.text.shownLine(mark.line - 1), let line = room.range(of: shownLine)
                else { continue }
                let lower = line.location + mark.range.lowerBound
                let upper = min(NSMaxRange(line), line.location + mark.range.upperBound)
                guard lower < upper else { continue }
                let color = NSColor.findHighlightColor.withAlphaComponent(mark.current ? 0.55 : 0.25)
                // In the text colour: a syntax colour on the wash can be unreadable.
                layout.addTemporaryAttributes([.backgroundColor: color, .foregroundColor: NSColor.labelColor],
                                              forCharacterRange: NSRange(location: lower, length: upper - lower))
            }
        }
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
