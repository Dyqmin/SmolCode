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
        context.coordinator.textView = textView
        context.coordinator.ruler = ruler
        textView.drawExtras = { [weak coordinator = context.coordinator] rect in coordinator?.drawDiff(in: rect) }
        textView.clickExtras = { [weak coordinator = context.coordinator] point in coordinator?.clickFold(at: point) ?? false }
        textView.copiedText = { [weak coordinator = context.coordinator] range in coordinator?.fileText(for: range) }
        layout.excluded = { [weak coordinator = context.coordinator] rect in coordinator?.removedFrames(in: rect) ?? [] }
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        ruler.drawExtras = { [weak coordinator = context.coordinator] lines in coordinator?.drawGutterDiff(lines) }
        ruler.topRoom = { [weak coordinator = context.coordinator] in coordinator?.topRoom ?? 0 }
        ruler.textRect = { [weak coordinator = context.coordinator] line in coordinator?.lineRect(line) }
        ruler.foldAt = { [weak coordinator = context.coordinator] point, gutter in coordinator?.foldHit(at: point, gutter: gutter) }
        ruler.onFoldHover = { [weak coordinator = context.coordinator] hit in coordinator?.hoverFold(hit) }
        ruler.onFoldClick = { [weak coordinator = context.coordinator] hit in coordinator?.expand(hit) }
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
        // The code theme's tone may differ from the window's (ADR 0126): system and syntax colors resolve in it.
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        if let text = coordinator.textView {
            let color = CodeTextView.textColor(context.environment.theme)
            if text.textColor != color { text.textColor = color }
        }
        coordinator.ruler?.onAdd = onAddComment.map { add in { [weak coordinator] line in
            let line = (coordinator?.fileLine(line - 1) ?? line - 1) + 1
            add(line...line)
        } }
        coordinator.onAddComment = onAddComment
        coordinator.onAttach = onAttach
        coordinator.onVisibleLines = onVisibleLines
        coordinator.onExpand = onExpand
        coordinator.show(id: id, path: path ?? id, version: version, text: text, spans: spans, folds: folds)
        coordinator.setDiff(diff)
        coordinator.setCards(cards)
        coordinator.setMarks(marks)
        coordinator.restoreAnchor()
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
            let shownLines = selection.length > 0 ? ruler.lines(of: selection)
                : ruler.lines(of: NSRange(location: min(charIndex, max(0, (view.string as NSString).length - 1)), length: 0))
            // The file's lines; across a fold, its lines too.
            let lines = (fileLine(shownLines.lowerBound - 1) + 1)...(fileLine(shownLines.upperBound - 1) + 1)
            var items: [NSMenuItem] = []
            if let onAttach, selection.length > 0 {
                let text = fileText(for: selection) ?? (view.string as NSString).substring(with: selection)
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
        /// The shown file's path, for the removed lines' language.
        private var path = ""
        /// Bumped whenever the text view's text is replaced (a new text, or other lines folded): what was worked out
        /// for the old one (the diff's blocks, the marks) is worked out again.
        private var generation = 0

        // MARK: Folded lines (ADR 0145)

        /// The lines shown, and the shown text's way to the file's lines and offsets; nil while all show.
        private var shownFolds: LineFolds?
        private var folded: FoldedText?
        /// The file's whole text, its length (UTF-16) and where its lines start (worked out once it folds).
        private var fileText = ""
        private var fileLength = 0
        private var fileStarts: [Int]?
        /// The folds' bars: under a shown line, and above the first.
        private var foldBelow: [Int: Range<Int>] = [:]
        private var foldAbove: Range<Int>?
        private var hoveredFold: FoldHit?
        var onExpand: ((Range<Int>) -> Void)?

        /// The file's line (0-based) shown as line `line` of the text view.
        func fileLine(_ line: Int) -> Int { folded?.fileLine(line) ?? line }

        /// The text view's line showing the file's line `line`; nil when it's folded.
        private func shownLine(_ line: Int) -> Int? { folded.map { $0.shownLine(line) } ?? line }

        /// The file's text under a range of the shown text (across a fold, the folded lines too); nil while all show.
        func fileText(for range: NSRange) -> String? {
            guard let folded else { return nil }
            return (fileText as NSString).substring(with: folded.fileRange(range))
        }

        /// A fold bar's height: a line and a little room.
        private var barHeight: CGFloat { RemovedLines.lineHeight + theme.spacing.s }

        /// Where each fold bar meeting `lines` is drawn, in text view coordinates: above the first line over its
        /// removed lines, under a line after its cards and removed lines.
        private func foldRects(_ lines: ClosedRange<Int>) -> [(Range<Int>, NSRect)] {
            guard let textView, foldAbove != nil || !foldBelow.isEmpty else { return [] }
            var rects: [(Range<Int>, NSRect)] = []
            if let above = foldAbove, lines.contains(0), let first = lineRect(0) {
                rects.append((above, NSRect(x: 0, y: first.minY - topRoom, width: textView.bounds.width, height: barHeight)))
            }
            for line in lines {
                guard let fold = foldBelow[line], let text = lineRect(line) else { continue }
                let removed = removedBelow[line]?.height(width: removedWidth) ?? 0
                rects.append((fold, NSRect(x: 0, y: text.maxY + (cardRoom[line] ?? 0) + removed, width: textView.bounds.width,
                                           height: barHeight)))
            }
            return rects
        }

        /// The fold bar at `point` (text view coordinates) and what a click there shows: in the gutter (`gutter`, the
        /// ruler's x) the arrow there, elsewhere all its lines.
        func foldHit(at point: NSPoint, gutter: CGFloat?) -> FoldHit? {
            guard let folded, let ruler, let textView,
                  let lines = lines(in: NSRect(x: 0, y: point.y - 1, width: textView.bounds.width, height: 2)),
                  let (fold, frame) = foldRects(lines).first(where: { $0.1.minY <= point.y && point.y < $0.1.maxY })
            else { return nil }
            guard let gutter else { return FoldHit(fold: fold, arrow: .all, gutter: false) }
            let arrows = ruler.arrowRects(LineFolds.arrows(fold, lineCount: folded.lineCount), height: frame.height)
            let arrow = arrows.min { abs($0.1.midX - gutter) < abs($1.1.midX - gutter) }?.0 ?? .all
            return FoldHit(fold: fold, arrow: arrow, gutter: true)
        }

        /// The pointer moved over a fold's bar (or off them): its wash deepens, and it says what a click does.
        func hoverFold(_ hit: FoldHit?) {
            guard hit != hoveredFold, let textView else { return }
            hoveredFold = hit
            textView.toolTip = hit.map { $0.gutter ? nil : $0.arrow.help($0.fold) } ?? nil
            ruler?.foldHelp = hit.flatMap { $0.gutter ? $0.arrow.help($0.fold) : nil }
            textView.needsDisplay = true
            ruler?.needsDisplay = true
        }

        /// A click on a fold's bar in the text shows all its lines.
        func clickFold(at point: NSPoint) -> Bool {
            guard let hit = foldHit(at: point, gutter: nil) else { return false }
            expand(hit)
            return true
        }

        /// Shows a fold's lines, keeping the lines above its bar where they are.
        func expand(_ hit: FoldHit) {
            guard let onExpand, let clip = textView?.enclosingScrollView?.contentView else { return }
            if hit.fold.lowerBound > 0, let line = shownLine(hit.fold.lowerBound - 1), let rect = lineRect(line) {
                clickAnchor = .line(hit.fold.lowerBound - 1, rect.minY - clip.bounds.minY)
            } else {
                clickAnchor = .origin(clip.bounds.origin)
            }
            hoveredFold = nil
            onExpand(hit.arrow.lines(of: hit.fold))
        }

        /// Draws the fold bars meeting `rect`: a wash, deeper under the pointer, and how many lines are folded.
        private func drawFolds(_ lines: ClosedRange<Int>, in rect: NSRect) {
            guard let textView else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.ui(size: theme.type.uiCaption), .foregroundColor: ThemeText.color(.secondary, in: theme),
            ]
            let x = textView.textContainerOrigin.x + (textView.textContainer?.lineFragmentPadding ?? 0)
            for (fold, frame) in foldRects(lines) where frame.intersects(rect) {
                foldWash(hovered: hoveredFold?.fold == fold).setFill()
                frame.intersection(rect).fill(using: .sourceOver)
                let label = "\(fold.count) unchanged line\(fold.count == 1 ? "" : "s")" as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: x, y: frame.midY - size.height / 2), withAttributes: attributes)
            }
        }

        private func foldWash(hovered: Bool) -> NSColor {
            CodeTextView.textColor(theme).withAlphaComponent(hovered ? 0.1 : 0.05)  // raw: the fold bar's wash
        }

        /// A place to keep in view while the text is replaced: a file line and how far below the view's top its text
        /// starts, or the scroll position.
        private enum Anchor {
            case line(Int, CGFloat)
            /// How far the view is scrolled from the text's start: the gutter's width (an inset) may change with the text.
            case origin(NSPoint)
        }

        /// Kept in view once the replaced text has its room (`restoreAnchor`), and the one a fold's click asks for.
        private var anchor: Anchor?
        private var clickAnchor: Anchor?

        /// The file line at the top of the view and how far below the view's top its text starts.
        private func topAnchor() -> Anchor? {
            guard let textView, let clip = textView.enclosingScrollView?.contentView,
                  let lines = lines(in: textView.visibleRect) else { return nil }
            for line in lines {
                guard let rect = lineRect(line), rect.maxY > clip.bounds.minY else { continue }
                return .line(fileLine(line), rect.minY - clip.bounds.minY)
            }
            return nil
        }

        /// Scrolls the anchor kept while the text was replaced back to where it was.
        func restoreAnchor() {
            guard let anchor, let textView, let layout = textView.layoutManager, let ruler,
                  let clip = textView.enclosingScrollView?.contentView else { return }
            self.anchor = nil
            switch anchor {
            case .origin(let origin):
                clip.scroll(to: NSPoint(x: origin.x - clip.contentInsets.left, y: origin.y))
            case .line(let file, let offset):
                let line = folded?.shownLine(atOrAfter: file) ?? file
                guard let range = ruler.paragraphRange(min(line, max(0, ruler.lineCount - 1)), length: (textView.string as NSString).length)
                else { return }
                // Non-contiguous layout only estimates where text it hasn't laid out sits.
                layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
                guard let rect = lineRect(min(line, max(0, ruler.lineCount - 1))) else { return }
                let y = max(0, min(rect.minY - offset, textView.bounds.height - clip.bounds.height))
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            }
            textView.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        /// Colours the text being drawn from its spans: temporary attributes worked out at draw time, so a long
        /// file costs no attribute run per span (a 900 KB file has ~100,000) and showing it adds none. A mark's
        /// text colour wins.
        func layoutManager(_ layoutManager: NSLayoutManager, shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                           forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                           effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
            guard let colors else { return attrs }
            let color: NSColor?, range: NSRange
            if let folded, let segment = folded.segment(offset: charIndex) {
                // The spans are the file's: look up the file's offset, and keep the run within the segment.
                let run = colors.run(at: segment.offset + charIndex - segment.shownOffset, length: fileLength)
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
            guard let textView, let layout = textView.layoutManager, let ruler, shown != nil,
                  marked.map({ $0.marks != marks || $0.generation != generation }) ?? !marks.isEmpty
            else { return }
            marked = (marks, generation)
            let length = (textView.string as NSString).length
            for key in [NSAttributedString.Key.backgroundColor, .foregroundColor] {
                layout.removeTemporaryAttribute(key, forCharacterRange: NSRange(location: 0, length: length))
            }
            for mark in marks {
                guard let shownLine = shownLine(mark.line - 1), let line = ruler.paragraphRange(shownLine, length: length)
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

        // MARK: Room under lines

        /// Room under a line (0-based) for its cards and a fold's bar (`roomUnder` adds the removed lines), made by the layout manager's
        /// delegate (no paragraph style in the text: the room works on a last line without a line break too).
        private var room: [Int: CGFloat] = [:]
        /// The lines with room under them by where each ends (UTF-16 offset after its line break), as the delegate sees
        /// fragments.
        private var lineByEnd: [Int: Int] = [:]
        /// The fold's bar above the first line.
        private var topBar: CGFloat = 0
        /// Lines whose removed lines changed since their room was made.
        private var removedChanged: Set<Int> = []

        /// The room under a line: its cards and fold's bar, and the removed lines drawn there. Those are measured when the
        /// line is laid out, so a width change, which lays the text out again, measures only what's near the view.
        private func roomUnder(_ line: Int) -> CGFloat {
            (room[line] ?? 0) + (removedBelow[line]?.height(width: removedWidth) ?? 0)
        }

        /// The room above the first line: the fold's bar and the lines removed before it.
        var topRoom: CGFloat { topBar + (removedAbove?.height(width: removedWidth) ?? 0) }

        /// Grows a line's first fragment by the room above it and its last one by the room under it (the used rect
        /// too, so the text view's height takes it in, even after the last line).
        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
            guard topBar > 0 || removedAbove != nil || !lineByEnd.isEmpty else { return false }
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            var changed = false
            let topRoom = characters.location == 0 ? topRoom : 0
            if topRoom > 0 {
                lineFragmentRect.pointee.size.height += topRoom
                lineFragmentUsedRect.pointee.size.height += topRoom
                baselineOffset.pointee += topRoom
                changed = true
            }
            if let line = lineByEnd[NSMaxRange(characters)] {
                let extra = roomUnder(line)
                lineFragmentRect.pointee.size.height += extra
                lineFragmentUsedRect.pointee.size.height += extra
                changed = true
            }
            return changed
        }

        /// Sets the cards' and folds' room under each line and above the first, laying out again only the lines whose room
        /// changed (also by their removed lines).
        private func setRoom(_ new: [Int: CGFloat], top: CGFloat) {
            guard new != room || top != topBar || !removedChanged.isEmpty, let textView, let layout = textView.layoutManager,
                  let ruler else { return }
            let length = (textView.string as NSString).length
            var changed = Set(new.keys).union(room.keys).filter { new[$0] != room[$0] }.union(removedChanged)
            if top != topBar { changed.insert(0) }
            room = new
            topBar = top
            removedChanged = []
            lineByEnd = [:]
            for line in Set(new.keys).union(removedBelow.keys) {
                guard let range = ruler.paragraphRange(line, length: length), range.length > 0 else { continue }
                lineByEnd[NSMaxRange(range)] = line
            }
            for line in changed {
                guard let range = ruler.paragraphRange(line, length: length), range.length > 0 else { continue }
                layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
            textView.needsDisplay = true
            ruler.needsDisplay = true
        }

        /// Where line `line`'s text is in the text view, without the room above or under it; nil for a line that
        /// isn't there (or the empty one after a last line break).
        func lineRect(_ line: Int) -> NSRect? {
            guard let textView, let layout = textView.layoutManager, let ruler,
                  let range = ruler.paragraphRange(line, length: (textView.string as NSString).length), range.length > 0
            else { return nil }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            let first = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = glyphs.length == 1 ? first : layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            let top = first.minY + (line == 0 ? topRoom : 0)
            let bottom = last.maxY - roomUnder(line)
            let origin = textView.textContainerOrigin
            return NSRect(x: 0, y: top + origin.y, width: textView.bounds.width, height: max(0, bottom - top))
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
        /// The room the cards take under each line (0-based); removed lines go after it.
        private var cardRoom: [Int: CGFloat] = [:]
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

        var onVisibleLines: ((ClosedRange<Int>) -> Void)?

        /// Tells which lines are in view (1-based) as the view scrolls.
        @objc func scrolled() {
            guard let onVisibleLines, let textView, let lines = lines(in: textView.visibleRect) else { return }
            onVisibleLines((fileLine(lines.lowerBound) + 1)...(fileLine(lines.upperBound) + 1))
        }

        /// Where the removed lines meeting `rect` are drawn: the selection isn't filled over them.
        func removedFrames(in rect: NSRect) -> [NSRect] {
            guard removedAbove != nil || !removedBelow.isEmpty || foldAbove != nil || !foldBelow.isEmpty,
                  let lines = lines(in: rect) else { return [] }
            return removedRects(lines).map(\.1) + foldRects(lines).map(\.1)
        }

        @objc func widthChanged() {
            guard cardWidth != width else { return }
            width = cardWidth
            setCards(cards)
        }

        /// Gives each line the room for its cards and the removed lines after it, and lays the cards over it.
        private func layoutCards() {
            guard let textView, let storage = textView.textStorage, let ruler else { return }
            var wanted: [Int: CGFloat] = [:]
            for card in cards {
                guard let host = hosts[card.id], host.height > 0, let line = shownLine(card.line - 1) else { continue }
                wanted[line, default: gap] += host.height + gap
            }
            cardRoom = wanted
            for line in foldBelow.keys { wanted[line, default: 0] += barHeight }
            setRoom(wanted, top: foldAbove == nil ? 0 : barHeight)
            let origin = textView.textContainerOrigin
            let padding = textView.textContainer?.lineFragmentPadding ?? 0
            var next: [Int: CGFloat] = [:]
            for card in cards {
                guard let host = hosts[card.id] else { continue }
                guard let line = shownLine(card.line - 1),
                      let range = ruler.paragraphRange(line, length: storage.length), range.length > 0 || storage.length == 0,
                      let y = next[line] ?? lineRect(line).map({ $0.maxY + gap }) else {
                    host.controller.view.isHidden = true
                    continue
                }
                host.controller.view.isHidden = host.height == 0
                host.controller.view.frame = NSRect(x: origin.x + padding, y: y, width: cardWidth, height: max(host.height, 1))
                next[line] = y + host.height + gap
            }
            ruler.needsDisplay = true
        }

        // MARK: Diff (ADR 0145)

        private var diff: LineChanges?
        /// The text the diff was applied to (`generation`).
        private var diffShown: Int?
        /// Removed lines by the line they're drawn under, and those removed before the first line.
        private var removedBelow: [Int: RemovedLines] = [:]
        private var removedAbove: RemovedLines?
        private var removedHighlight: Task<Void, Never>?

        /// The removed lines' text width: the code's, so they wrap where it would.
        private var removedWidth: CGFloat {
            guard let container = textView?.textContainer else { return 0 }
            return container.size.width
        }

        /// The removed lines' text color (the code's), and the theme they were colored in.
        private var removedColor: NSColor?

        func setDiff(_ new: LineChanges?) {
            let color = CodeTextView.textColor(theme)
            guard shown != nil, new != diff || diffShown != generation || color != removedColor,
                  let textView, let ruler else { return }
            diff = new
            diffShown = generation
            removedColor = color
            removedChanged.formUnion(removedBelow.keys)
            if removedAbove != nil { removedChanged.insert(0) }
            removedBelow = [:]
            removedAbove = nil
            let lines = ruler.lineCount
            for (fileBefore, gone) in new?.removed ?? [:] where !gone.isEmpty && lines > 0 {
                let before = folded?.shownLine(atOrAfter: fileBefore) ?? fileBefore
                if before <= 0 {
                    removedAbove = RemovedLines(gone + (removedAbove?.lines ?? []), color: color)
                } else {
                    let line = min(before, lines) - 1  // past the last line: under it
                    removedBelow[line] = RemovedLines((removedBelow[line]?.lines ?? []) + gone, color: color)
                }
            }
            removedChanged.formUnion(removedBelow.keys)
            if removedAbove != nil { removedChanged.insert(0) }
            textView.needsDisplay = true
            ruler.needsDisplay = true
            // Their syntax colours, each block on its own, off the main thread; they show plain until then.
            removedHighlight?.cancel()
            let blocks = Array(removedBelow.values) + (removedAbove.map { [$0] } ?? [])
            guard !blocks.isEmpty, let language = CodeLanguage(path: path) else { return }
            let texts = blocks.map(\.text)
            removedHighlight = Task { [weak self] in
                let spans = await Task.detached(priority: .utility) {
                    texts.map { Highlighter.shared.spans(for: $0, language: language) }
                }.value
                guard !Task.isCancelled, let self else { return }
                for (block, spans) in zip(blocks, spans) { block.color(spans) }
                self.textView?.needsDisplay = true
            }
        }

        private var addedWash: NSColor { NSColor(hex: theme.palette.added).withAlphaComponent(0.14) }  // raw: the diff's line wash
        private var removedWash: NSColor { NSColor(hex: theme.palette.removed).withAlphaComponent(0.14) }  // raw: the diff's line wash

        /// The lines whose text or room meets `rect` (text view coordinates).
        private func lines(in rect: NSRect) -> ClosedRange<Int>? {
            guard let textView, let layout = textView.layoutManager, let container = textView.textContainer, let ruler,
                  (textView.string as NSString).length > 0 else { return nil }
            let origin = textView.textContainerOrigin
            let glyphs = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let first = ruler.lineIndex(containing: characters.location)
            return first...max(first, ruler.lineIndex(containing: max(characters.location, NSMaxRange(characters) - 1)))
        }

        /// Where each removed block meeting `lines` is drawn, in text view coordinates.
        private func removedRects(_ lines: ClosedRange<Int>) -> [(RemovedLines, NSRect)] {
            guard let textView else { return [] }
            var rects: [(RemovedLines, NSRect)] = []
            if let above = removedAbove, lines.contains(0), let first = lineRect(0) {
                let height = above.height(width: removedWidth)
                rects.append((above, NSRect(x: 0, y: first.minY - height, width: textView.bounds.width, height: height)))
            }
            for line in lines {
                guard let block = removedBelow[line], let text = lineRect(line) else { continue }
                let height = block.height(width: removedWidth)
                rects.append((block, NSRect(x: 0, y: text.maxY + (cardRoom[line] ?? 0), width: textView.bounds.width, height: height)))
            }
            return rects
        }

        /// Washes the added lines and draws the removed ones (the text view calls it before drawing the text).
        func drawDiff(in rect: NSRect) {
            guard let textView, let lines = lines(in: rect) else { return }
            drawFolds(lines, in: rect)
            guard let diff, !diff.isEmpty else { return }
            addedWash.setFill()
            for line in lines where diff.added.contains(fileLine(line)) {
                lineRect(line)?.intersection(rect).fill(using: .sourceOver)
            }
            let x = textView.textContainerOrigin.x
            for (block, frame) in removedRects(lines) where frame.intersects(rect) {
                removedWash.setFill()
                frame.intersection(rect).fill(using: .sourceOver)
                block.draw(at: NSPoint(x: x, y: frame.minY), width: removedWidth, in: rect)
            }
        }

        /// The same washes across the line numbers' gutter, and the folds' arrows.
        func drawGutterDiff(_ lines: ClosedRange<Int>) {
            guard let textView, let ruler else { return }
            let width = ruler.bounds.width
            func fill(_ rect: NSRect, _ color: NSColor) {
                let y = ruler.convert(NSPoint(x: 0, y: rect.minY), from: textView).y
                color.setFill()
                NSRect(x: 0, y: y, width: width, height: rect.height).fill(using: .sourceOver)
            }
            if let folded {
                for (fold, frame) in foldRects(lines) {
                    fill(frame, foldWash(hovered: hoveredFold?.fold == fold))
                    let y = ruler.convert(NSPoint(x: 0, y: frame.minY), from: textView).y
                    let arrows = LineFolds.arrows(fold, lineCount: folded.lineCount)
                    for (arrow, rect) in ruler.arrowRects(arrows, height: frame.height) {
                        let hovered = hoveredFold.map { $0.fold == fold && $0.gutter && $0.arrow == arrow } ?? false
                        ruler.drawArrow(arrow, in: rect.offsetBy(dx: 0, dy: y), hovered: hovered)
                    }
                }
            }
            guard let diff, !diff.isEmpty else { return }
            for line in lines where diff.added.contains(fileLine(line)) {
                if let rect = lineRect(line) { fill(rect, addedWash) }
            }
            for (_, frame) in removedRects(lines) { fill(frame, removedWash) }
        }

        /// Scrolls `line` (1-based) into the middle of the view, once per token, when it's there.
        func reveal(line: Int, token: Int) {
            guard revealed != token, let textView, let storage = textView.textStorage, let ruler,
                  let range = ruler.paragraphRange(folded?.shownLine(atOrAfter: line - 1) ?? line - 1, length: storage.length),
                  storage.length > 0 else { return }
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

        /// Shows `text` (its shown lines when `folds` folds some). The same file shown again (another version, other
        /// lines folded) keeps the line at the top of the view, or the lines above a clicked fold, where they were.
        func show(id: String, path: String, version: Int, text: String, spans: PackedSpans?, folds: LineFolds?) {
            guard let textView, let storage = textView.textStorage else { return }
            defer { clickAnchor = nil }
            let folds = folds.flatMap { $0.folds.isEmpty ? nil : $0 }
            let sameFile = shown?.id == id
            let newText = shown?.id != id || shown?.version != version
            if newText || folds != shownFolds {
                let origin = (textView.enclosingScrollView?.contentView).map {
                    NSPoint(x: $0.bounds.origin.x + $0.contentInsets.left, y: $0.bounds.origin.y)
                }
                // Other lines folded: the line at the top stays (laying out the text up to it, short while folded). A
                // new version alone keeps the scroll position: laying out a long file up to the line would cost
                // seconds on every reload.
                let line = folds != shownFolds ? clickAnchor ?? topAnchor() : nil
                anchor = sameFile ? line ?? origin.map(Anchor.origin) : nil
                if newText {
                    fileText = text
                    fileStarts = nil
                    colored = false
                    colors = nil
                }
                if let folds {
                    if fileStarts == nil {
                        fileStarts = FoldedText.lineStarts(text)
                        fileLength = text.utf16.count
                    }
                    folded = FoldedText(fileText as NSString, starts: fileStarts ?? [0], folds: folds)
                } else {
                    folded = nil
                }
                let shownText = folded?.text ?? text
                ruler?.folded = folded
                ruler?.textChanged(shownText)
                // Before the text goes in, so a long line is never laid out wrapped.
                setWrapping((ruler?.longestLine ?? 0) <= Highlighter.maxLineLength)
                storage.setAttributedString(NSAttributedString(string: shownText, attributes: [
                    .font: CodeTextView.font, .foregroundColor: CodeTextView.textColor(theme),
                ]))
                shown = (id, version)
                self.path = path
                shownFolds = folds
                generation += 1
                foldAbove = nil
                foldBelow = [:]
                for fold in folded?.folds ?? [] {
                    if let under = fold.under { foldBelow[under] = fold.lines } else { foldAbove = fold.lines }
                }
                hoverFold(nil)
                // The new text is laid out afresh: its room comes again with the cards and the diff.
                room = [:]
                lineByEnd = [:]
                topBar = 0
                removedBelow = [:]
                removedAbove = nil
                removedChanged = []
                if !sameFile { revealed = nil }
                layoutCards()
                if !sameFile { textView.scrollToBeginningOfDocument(nil) }
                DispatchQueue.main.async { [weak self] in self?.scrolled() }  // what's in view once it's laid out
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
    /// Lines with text: not the empty one after a last line break.
    var lineCount: Int { lineStarts.count - (lineStarts.count > 1 && lineStarts.last == textLength ? 1 : 0) }
    private var textLength = 0
    /// Room above the first line (removed lines drawn there): its number goes under it.
    var topRoom: () -> CGFloat = { 0 }
    /// Draws behind the numbers of these lines (the diff's washes).
    var drawExtras: ((ClosedRange<Int>) -> Void)?
    /// Where a line's text is in the text view, without the room around it.
    var textRect: ((Int) -> NSRect?)?
    /// The shown text's way to the file's lines while some fold (ADR 0145): the numbers are the file's.
    var folded: FoldedText?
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
        textLength = offset
        longestLine = max(longest, offset - starts[starts.count - 1])
        hovered = nil
        updateThickness()
    }

    private func updateThickness() {
        let digits = max(2, String(folded?.lineCount ?? lineStarts.count).count)
        ruleThickness = ceil(CGFloat(digits) * CodeTextView.charWidth + 2 * CodeTextView.gutterMargin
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
        let line = lineIndex(containing: layout.characterIndexForGlyph(at: glyph))
        // Not over the room around the text (cards, removed lines).
        guard let text = textRect?(line) else { return nil }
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
        var line = lineIndex(containing: characters.location)
        if let drawExtras, line < lineStarts.count {
            var last = lineIndex(containing: max(characters.location, NSMaxRange(characters) - 1))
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
            let y = convert(NSPoint(x: 0, y: fragment.minY + inset + (line == 0 ? topRoom() : 0)), from: textView).y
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

    func lineIndex(containing offset: Int) -> Int {
        var (low, high) = (0, lineStarts.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

/// The code view's text view: it lets its coordinator draw the diff's washes, removed lines and fold bars under the
/// text, take clicks on the bars, and copy the file's text across a fold.
final class CodeNSTextView: NSTextView {
    /// AppKit keeps the first visible line at the top edge when a new width wraps the text again. At the top of the file that
    /// scrolled the space above line 1 away, so there it stays at the top.
    override func setFrameSize(_ newSize: NSSize) {
        guard let clip = superview as? NSClipView else { return super.setFrameSize(newSize) }
        let top = -clip.contentInsets.top
        let atTop = clip.bounds.minY <= top
        super.setFrameSize(newSize)
        guard atTop, clip.bounds.minY > top else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    var drawExtras: ((NSRect) -> Void)?
    /// Handles a click at a point (a fold's bar): true when it did.
    var clickExtras: ((NSPoint) -> Bool)?
    /// The file's text under a range of the shown text, when it isn't the same.
    var copiedText: ((NSRange) -> String?)?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawExtras?(rect)
    }

    override func mouseDown(with event: NSEvent) {
        if clickExtras?(convert(event.locationInWindow, from: nil)) == true { return }
        super.mouseDown(with: event)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let ranges = selectedRanges.map(\.rangeValue)
        guard ranges.count == 1, types.contains(.string), let text = copiedText?(ranges[0]) else {
            return super.writeSelection(to: pboard, types: types)
        }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }
}

/// A fold bar under the pointer (ADR 0145) and what clicking there shows: in the gutter, the arrow there.
struct FoldHit: Equatable {
    let fold: Range<Int>
    let arrow: LineFolds.Arrow
    let gutter: Bool
}

/// The code view's layout manager: the selection's fill leaves out the removed lines drawn in the room between lines
/// (the room is part of a line's fragment, which a selection across it fills).
final class CodeLayoutManager: NSLayoutManager {
    var excluded: (@MainActor (NSRect) -> [NSRect])?

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        let rects = UnsafeBufferPointer(start: rectArray, count: rectCount)
        let bounds = rects.reduce(NSRect.null) { $0.union($1) }
        let excluded = self.excluded  // drawing runs on the main thread
        let holes = excluded.map { find in MainActor.assumeIsolated { find(bounds) } } ?? []
        guard !holes.isEmpty else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(rect: bounds)
        for hole in holes { clip.append(NSBezierPath(rect: hole)) }
        clip.windingRule = .evenOdd
        clip.addClip()
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Lines a diff removed, drawn between the code's lines (ADR 0145), not selectable (they aren't in the file). Their
/// height is arithmetic when no line can wrap (monospaced: the widest line fits); a text layout of their own, wrapped
/// at the code's width, is made only to measure lines that may wrap and to draw them when they're on screen, so
/// thousands of blocks cost little until they're seen.
@MainActor final class RemovedLines {
    let lines: [String]
    let text: String
    private let color: NSColor
    private var spans: [HighlightSpan] = []
    /// The widest line's width at most (a tab counted as a whole tab stop, anything past ASCII as two characters).
    private let widest: CGFloat
    private var stack: (storage: NSTextStorage, layout: NSLayoutManager, container: NSTextContainer)?
    private var measured: (width: CGFloat, height: CGFloat)?

    /// How many blocks were measured with a text layout (for tests).
    private(set) static var measurements = 0

    static let lineHeight = NSLayoutManager().defaultLineHeight(for: CodeTextView.font)
    /// The tab stops' default interval (TextKit's: 28 pt).
    private static let tabWidth: CGFloat = 28  // raw: NSParagraphStyle.default's tab interval

    init(_ lines: [String], color: NSColor) {
        self.lines = lines
        self.color = color
        text = lines.joined(separator: "\n")
        widest = lines.map { line in
            line.utf16.reduce(CGFloat(0)) { $0 + ($1 == 0x09 ? Self.tabWidth : $1 < 0x80 ? CodeTextView.charWidth : 2 * CodeTextView.charWidth) }
        }.max() ?? 0
    }

    /// Colours the lines from their spans (`Highlighter.spans` of `text`). Colours change no layout.
    func color(_ spans: [HighlightSpan]) {
        self.spans = spans
        if let stack { apply(spans, to: stack.storage) }
    }

    private func apply(_ spans: [HighlightSpan], to storage: NSTextStorage) {
        let length = storage.length
        storage.beginEditing()
        for span in spans where NSMaxRange(span.range) <= length {
            guard let color = SyntaxPalette.nsColor(for: span.name, scope: .code) else { continue }
            storage.addAttribute(.foregroundColor, value: color, range: span.range)
        }
        storage.endEditing()
    }

    private func layout(width: CGFloat) -> (storage: NSTextStorage, layout: NSLayoutManager, container: NSTextContainer) {
        let stack = self.stack ?? {
            let storage = NSTextStorage(string: text, attributes: [.font: CodeTextView.font, .foregroundColor: color])
            let layout = NSLayoutManager()
            let container = NSTextContainer()
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
            apply(spans, to: storage)
            return (storage, layout, container)
        }()
        self.stack = stack
        if stack.container.size.width != width {
            stack.container.size = NSSize(width: max(width, 1), height: CGFloat.greatestFiniteMagnitude)
        }
        return stack
    }

    /// Its height at `width` (the code's text container width, its padding included).
    func height(width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        let padding = 2 * (stack?.container.lineFragmentPadding ?? 5)  // raw: NSTextContainer's default padding
        let height: CGFloat
        if widest <= width - padding || width < 100 {  // raw: not sized yet; measured again once it is
            height = CGFloat(lines.count) * Self.lineHeight
        } else {
            Self.measurements += 1
            let stack = layout(width: width)
            stack.layout.ensureLayout(for: stack.container)
            height = ceil(stack.layout.usedRect(for: stack.container).height)
        }
        measured = (width, height)
        return height
    }

    /// Draws the lines meeting `dirty` with the container's origin at `origin` (in a flipped view), wrapped at `width`.
    func draw(at origin: NSPoint, width: CGFloat, in dirty: NSRect) {
        let stack = layout(width: width)
        let glyphs = stack.layout.glyphRange(forBoundingRect: dirty.offsetBy(dx: -origin.x, dy: -origin.y), in: stack.container)
        guard glyphs.length > 0 else { return }
        stack.layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}
