import AppKit

/// Measuring reply text: row heights in the transcript come from here, so measuring a row never creates an `NSTextView`.
extension ReplyTextCache {
    /// One measuring layout per width (up to 8): a row is measured at more than one width per update (SwiftUI's
    /// proposals), and one shared container flipping between them threw away its layout every time, so a
    /// streaming reply could never be laid out from its changed paragraph only (`replaceText`).
    private final class Measurer {
        let storage = NSTextStorage()
        let layout = ReplyLayoutManager()
        let container: NSTextContainer
        var used = 0
        /// The text `storage` holds.
        weak var document: Document?
        init(width: CGFloat) {
            container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
        }
    }
    private static var measurers: [CGFloat: Measurer] = [:]
    private static var uses = 0

    /// Narrower than a word. As a row comes into view SwiftUI asks for its text's size at 0 and 52 pt too, before the column's
    /// width: laid out there, a letter or two to a line, it took longer than at its own.
    static func isTooNarrow(_ width: CGFloat) -> Bool { width < 60 }

    /// The text's height at `width`, as `ReplyNSTextView` lays it out.
    static func height(_ doc: Document, width: CGFloat) -> CGFloat {
        guard !isTooNarrow(width) else { return 0 }
        let w = width.rounded()
        if let h = doc.heights[w] { return h }
        uses += 1
        let m = measurers[w] ?? {
            if measurers.count >= 8, let oldest = measurers.min(by: { $0.value.used < $1.value.used })?.key {
                measurers.removeValue(forKey: oldest)
            }
            let m = Measurer(width: w)
            measurers[w] = m
            return m
        }()
        m.used = uses
        replaceText(of: m.storage, with: doc.text, known: doc.kept(over: m.document))
        m.document = doc
        m.layout.ensureLayout(for: m.container)
        let h = ceil(m.layout.usedRect(for: m.container).maxY)
        doc.heights[w] = h
        return h
    }

    /// The text's height at `width`, laid out by the text view showing it when there is one: given that width right
    /// after (a live resize re-measuring a visible row), the view then has no layout of its own to do. Measured apart
    /// as well, every visible reply was laid out twice on every frame of a resize. A view that doesn't get that width
    /// puts its text back at its own in its next layout pass (`ReplyNSTextView.layout`). Else like `height`.
    static func heightInView(_ doc: Document, width: CGFloat) -> CGFloat {
        let w = width.rounded()
        if let h = doc.heights[w] { return h }
        guard let view = doc.view, view.document === doc, view.window != nil, let layout = view.layoutManager,
              let container = view.textContainer else { return height(doc, width: w) }
        container.size = NSSize(width: w, height: container.size.height)
        layout.ensureLayout(for: container)
        if abs(view.bounds.width - w) > 0.5 { view.needsLayout = true }
        let h = ceil(layout.usedRect(for: container).maxY)
        doc.heights[w] = h
        return h
    }

    /// Puts `new` into `storage`, editing only what changed after the paragraph where the two first differ: the layout
    /// manager keeps the layout before the edit. A streaming reply only grows at its end, and setting its whole text
    /// laid it all out again on every update (a third of a long turn's CPU). The first `known` characters are the same
    /// in both, attributes and all (`Document.kept(over:)`), so they aren't compared: comparing a long reply's start on
    /// every update cost more and more.
    /// Returns whether it kept a prefix.
    @discardableResult
    static func replaceText(of storage: NSTextStorage, with new: NSAttributedString, known: Int = 0) -> Bool {
        let old = storage.string as NSString, next = new.string as NSString
        let limit = min(old.length, next.length)
        var common = min(known, limit)
        while common < limit, old.character(at: common) == next.character(at: common) { common += 1 }
        let start = common == 0 ? 0 : next.paragraphRange(for: NSRange(location: min(common, next.length - 1), length: 0)).location
        let unknown = NSRange(location: min(known, start), length: start - min(known, start))
        guard start > 0, unknown.length == 0
                || storage.attributedSubstring(from: unknown).isEqual(to: new.attributedSubstring(from: unknown)) else {
            storage.setAttributedString(new)
            return false
        }
        storage.replaceCharacters(in: NSRange(location: start, length: old.length - start),
                                  with: new.attributedSubstring(from: NSRange(location: start, length: next.length - start)))
        return true
    }
}
