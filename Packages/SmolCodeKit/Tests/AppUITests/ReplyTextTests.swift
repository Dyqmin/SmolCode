import AppKit
import Layouts
import Testing
@testable import AppUI

/// The AppKit reply text (ADR 0082): one selectable text per reply, laid out like the SwiftUI renderer.
@MainActor
struct ReplyTextTests {
    let style = ReplyTextStyle(Theme.default)
    let width: CGFloat = 640

    /// Lays `markdown` out the way `ReplyTextCache` measures it.
    private func layout(_ markdown: String) -> (NSTextStorage, ReplyLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: ReplyTextBuilder.attributed(MarkdownBlocks.parse(markdown), style: style))
        let layout = ReplyLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        return (storage, layout, container)
    }

    private func tableCard(_ storage: NSTextStorage, _ layout: ReplyLayoutManager) throws -> NSRect {
        var range = NSRange()
        let start = try #require((0..<storage.length).first { storage.attribute(.replyTable, at: $0, effectiveRange: nil) != nil })
        _ = storage.attribute(.replyTable, at: start, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length))
        return layout.tableCard(range, style: style, width: width)
    }

    private func firstLineTop(of text: String, _ storage: NSTextStorage, _ layout: ReplyLayoutManager) throws -> CGFloat {
        let at = (storage.string as NSString).range(of: text)
        #expect(at.location != NSNotFound)
        let glyph = layout.glyphIndexForCharacter(at: at.location)
        return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    static let table = "| A | B |\n|---|---|\n| one | two |\n| three | four |"

    @Test func aTableEndingTheReplyFitsInItsHeight() throws {
        let (storage, layout, container) = layout(Self.table)
        let card = try tableCard(storage, layout)
        let height = ceil(layout.usedRect(for: container).height)
        #expect(height >= card.maxY)
        #expect(height <= card.maxY + 2)
    }

    @Test func theBlockAfterATableStartsOneGapBelowItsCard() throws {
        let (storage, layout, _) = layout(Self.table + "\n\nAfter the table.")
        let card = try tableCard(storage, layout)
        let top = try firstLineTop(of: "After the table.", storage, layout)
        #expect(abs(top - (card.maxY + style.blockSpacing)) <= 2, "gap \(top - card.maxY), want \(style.blockSpacing)")
    }

    @Test func theCodeLabelIsDrawnNotCopied() {
        let (storage, _, _) = layout("```swift\nlet x = 1\n```")
        #expect(storage.string == "let x = 1")
        #expect(storage.attribute(.replyCodeBlock, at: 0, effectiveRange: nil) as? String == "swift")
    }

    /// The point of the renderer: one reply is one text, so a selection runs across every block.
    @Test func aReplyIsOneSelectableText() {
        let markdown = "Intro paragraph.\n\n- First bullet\n- Second bullet\n\n```\ncode()\n```\n\n" + Self.table + "\n\nClosing line."
        let view = ReplyNSTextView()
        view.textStorage?.setAttributedString(ReplyTextBuilder.attributed(MarkdownBlocks.parse(markdown), style: style))
        view.selectAll(nil)
        let selected = (view.string as NSString).substring(with: view.selectedRange())
        for part in ["Intro paragraph.", "First bullet", "Second bullet", "code()", "three", "four", "Closing line."] {
            #expect(selected.contains(part), "missing \(part)")
        }
        #expect(view.isSelectable && !view.isEditable)
    }

    @Test func measuredHeightMatchesTheViewsLayout() {
        let blocks = MarkdownBlocks.parse("A paragraph that wraps " + String(repeating: "onto more lines ", count: 20) + "\n\n- item\n\n```\nx\n```")
        let doc = ReplyTextCache.document(blocks, style: style)
        let measured = ReplyTextCache.height(doc, width: width)
        let view = ReplyNSTextView()
        view.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        view.textStorage?.setAttributedString(doc.text)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        #expect(measured == ceil(view.layoutManager!.usedRect(for: view.textContainer!).height))
    }
}
