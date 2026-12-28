import AppKit
import Highlighting
import Layouts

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
