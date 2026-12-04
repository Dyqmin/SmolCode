import AppKit
import Highlighting
import Layouts
import SwiftUI

/// The Files panel's code viewer (ADR 0112): a read-only, selectable AppKit text view with line numbers in a
/// ruler, wrapped lines and the find bar (⌘F). The text shows plain at once; `spans` color it when highlighting
/// finishes. TextKit 1 with non-contiguous layout, so a long file lays out only what's on screen.
struct CodeTextView: NSViewRepresentable {
    /// What's shown; a new `id` or `version` replaces the text, the same keeps the scroll position.
    let id: String
    let version: Int
    let text: String
    let spans: PackedSpans?

    static var font: NSFont { DiffLineCell.font }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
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
        textView.textColor = .labelColor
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
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(id: id, version: version, text: text, spans: spans)
    }

    @MainActor
    final class Coordinator {
        weak var textView: NSTextView?
        weak var ruler: LineNumberRuler?
        private var shown: (id: String, version: Int)?
        private var colored = false

        func show(id: String, version: Int, text: String, spans: PackedSpans?) {
            guard let textView, let storage = textView.textStorage else { return }
            let sameFile = shown?.id == id
            if shown?.id != id || shown?.version != version {
                let origin = textView.enclosingScrollView?.contentView.bounds.origin
                storage.setAttributedString(NSAttributedString(string: text, attributes: [
                    .font: CodeTextView.font, .foregroundColor: NSColor.labelColor,
                ]))
                shown = (id, version)
                colored = false
                ruler?.textChanged(text)
                if sameFile, let origin { textView.enclosingScrollView?.contentView.scroll(to: origin) }
                else { textView.scrollToBeginningOfDocument(nil) }
            }
            if let spans, !colored {
                colored = true
                storage.beginEditing()
                let length = storage.length
                var colors: [UInt8: NSColor?] = [:]
                var spans = spans.makeIterator()
                while let (location, spanLength, role) = spans.nextRaw() {
                    let range = NSRange(location: Int(location), length: Int(spanLength))
                    guard NSMaxRange(range) <= length else { continue }
                    let color = colors[role] ?? {
                        let color = SyntaxPalette.nsColor(for: PackedSpans.roleName(role))
                        colors[role] = color
                        return color
                    }()
                    if let color { storage.addAttribute(.foregroundColor, value: color, range: range) }
                }
                storage.endEditing()
            }
        }
    }
}

/// Line numbers beside a text view: the first line fragment of each line gets its number, right-aligned,
/// tertiary. Only the visible lines are drawn.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    /// UTF-16 offsets where each line starts.
    private var lineStarts: [Int] = [0]

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        clipsToBounds = true  // its edge line would otherwise run up over the tabs
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        scrollView.contentView.postsBoundsChangedNotifications = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func boundsChanged() { needsDisplay = true }

    func textChanged(_ text: String) {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        lineStarts = starts
        let digits = max(2, String(starts.count).count)
        ruleThickness = ceil(CGFloat(digits) * DiffLineCell.charWidth + 2 * DiffLineCell.margin)
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let visible = textView.visibleRect
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: DiffLineCell.font, .foregroundColor: ThemeText.color(.tertiary).withAlphaComponent(0.85),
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
            line += 1
        }
    }

    private func lineIndex(containing offset: Int) -> Int {
        var (low, high) = (0, lineStarts.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
