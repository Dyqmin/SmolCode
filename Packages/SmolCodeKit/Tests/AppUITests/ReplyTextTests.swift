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
        return layout.tableRect(range, style: style, width: width)
    }

    private func firstLineTop(of text: String, _ storage: NSTextStorage, _ layout: ReplyLayoutManager) throws -> CGFloat {
        let at = (storage.string as NSString).range(of: text)
        #expect(at.location != NSNotFound)
        let glyph = layout.glyphIndexForCharacter(at: at.location)
        return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    /// A streaming reply only grows: its text is edited from the changed paragraph on, and lays out like new.
    @Test func aGrowingReplyKeepsItsUnchangedParagraphs() throws {
        let parts = ["# Plan\n\nFirst paragraph with `code` and **bold**.", "\n\n- one\n- two", "\n- three\n\n```swift\nlet x = 1\n```",
                     "\n\nLast words", " and more."]
        let (storage, layout, container) = layout(parts[0])
        var text = parts[0]
        for part in parts.dropFirst() {
            text += part
            let next = ReplyTextBuilder.attributed(MarkdownBlocks.parse(text), style: style)
            #expect(ReplyTextCache.replaceText(of: storage, with: next))
            #expect(storage.isEqual(to: next))
            layout.ensureLayout(for: container)
            let fresh = self.layout(text)
            #expect(layout.usedRect(for: container).height == fresh.1.usedRect(for: fresh.2).height)
        }
    }

    /// A reply streaming in: its text after each character (mid-word, mid-fence, mid-table row).
    static func streamed(_ markdown: String) -> [String] {
        markdown.indices.map { String(markdown[...$0]) }
    }

    static let streamingReply = """
        # Streaming test

        Intro with `inline code`, **bold**, _italic_ and a [link](https://example.com).

        - first item
        - second item with `code`
          - nested item
          - another nested
        - third item

        1. one
        2. two

        After the lists.

        | Name | Value |
        |------|-------|
        | a    | 1     |
        | b    | 2     |

        Below the table, and
        #not a heading after all.

        - an item

          continued after a blank line
        - and one more

        > A quote that goes
        > over two lines.

        ---

        ```swift
        let x = 1
        func f() { print(x) }
        ```

        Setext heading
        --------------

        Last paragraph,
        with a soft break and a hard\u{20}\u{20}
        break.
        """

    /// A streaming reply is parsed again only from its last top-level block (ADR 0163's companion): every step gives
    /// the blocks a parse of the whole text gives. A link reference definition reaches back, so that text is parsed whole.
    @Test func aGrowingReplyParsesLikeTheWholeText() {
        for markdown in [Self.streamingReply, "See [the docs][d] first.\n\nThen more.\n\n[d]: https://example.com\n\nAnd [d] again."] {
            for text in Self.streamed(markdown) {
                #expect(StreamingMarkdown.blocks(text) == MarkdownBlocks.parse(text), "\(text.debugDescription)")
            }
        }
    }

    /// A streaming reply's text is built on the previous update's from its last unchanged block, and a text view
    /// holding the previous text keeps its start unchecked: both give exactly what building and setting it all gives.
    @Test func aGrowingReplyBuildsLikeTheWholeText() {
        let storage = NSTextStorage()
        var shown: ReplyTextCache.Document?, resumed = 0, steps = 0
        for text in Self.streamed(Self.streamingReply) {
            let blocks = StreamingMarkdown.blocks(text)
            let doc = ReplyTextCache.document(blocks, style: style, streaming: true)
            #expect(Self.same(doc.text, ReplyTextBuilder.attributed(blocks, style: style)), "\(text.debugDescription)")
            if doc.base != nil { resumed += 1 }
            ReplyTextCache.replaceText(of: storage, with: doc.text, known: doc.kept(over: shown))
            // Against a storage given the whole text: a storage adds what's missing (a font for a table's line breaks).
            #expect(Self.same(storage, NSTextStorage(attributedString: doc.text)), "\(text.debugDescription)")
            shown = doc
            steps += 1
        }
        #expect(resumed > steps / 2)
    }

    /// The same text, attributes and all, a table's cells compared by what they are: each build makes its own
    /// `NSTextTable`, and paragraph styles compare those by identity.
    static func same(_ a: NSAttributedString, _ b: NSAttributedString) -> Bool {
        func normalized(_ s: NSAttributedString) -> NSAttributedString {
            let m = NSMutableAttributedString(attributedString: s)
            m.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: m.length)) { value, range, _ in
                guard let p = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle, !p.textBlocks.isEmpty else { return }
                let cells = p.textBlocks.map { block -> String in
                    guard let c = block as? NSTextTableBlock else { return String(describing: type(of: block)) }
                    let padding = [NSRectEdge.minX, .maxX, .minY, .maxY].map { c.width(for: .padding, edge: $0) }
                    return "\(c.startingRow) \(c.rowSpan) \(c.startingColumn) \(c.columnSpan) \(c.table.numberOfColumns) "
                        + "\(c.value(for: .width)) \(padding) \(c.width(for: .border, edge: .maxY)) \(String(describing: c.borderColor(for: .maxY)))"
                }
                p.textBlocks = []
                m.addAttribute(.paragraphStyle, value: p, range: range)
                m.addAttribute(NSAttributedString.Key("test.cells"), value: cells.joined(separator: "; "), range: range)
            }
            return m
        }
        return a.string == b.string && normalized(a).isEqual(to: normalized(b))
    }

    static let table = "| A | B |\n|---|---|\n| one | two |\n| three | four |"

    @Test func aTableEndingTheReplyFitsInItsHeight() throws {
        let (storage, layout, container) = layout(Self.table)
        let card = try tableCard(storage, layout)
        let height = ceil(layout.usedRect(for: container).height)
        #expect(height >= card.maxY - 1)
        #expect(height <= card.maxY + 2)
    }

    @Test func theBlockAfterATableStartsOneGapBelowIt() throws {
        let (storage, layout, _) = layout(Self.table + "\n\nAfter the table.")
        let card = try tableCard(storage, layout)
        let top = try firstLineTop(of: "After the table.", storage, layout)
        #expect(abs(top - (card.maxY + style.blockSpacing)) <= 2, "gap \(top - card.maxY), want \(style.blockSpacing)")
    }

    /// Code in a narrow cell wraps between a path's or call's parts, and Copy doesn't carry the break points.
    @Test func inlineCodeWrapsAtDotsAndSlashesAndCopiesClean() {
        #expect(ReplyTextBuilder.codeBreaks("a.b/c") == "a\u{200B}.b/\u{200B}c")
        #expect(ReplyTextBuilder.codeBreaks("../x") == "../\u{200B}x")
        let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse("See `IApplication.Retrieve(appCode)`."), style: style)
        let copied = ReplyClipboard.inlineMarkdown(text, NSRange(location: 0, length: text.length))
        #expect(copied.contains("`IApplication.Retrieve(appCode)`"))
    }

    /// A line of only code in a cell is as tall as a line of text, so its chips don't run into the next line's.
    @Test func codeOnlyLinesInACellAreAsTallAsTextLines() {
        let code = (0..<40).map { "Part\($0)" }.joined(separator: ".")
        let md = "| A | B |\n|---|---|\n| x `\(code)` y | " + String(repeating: "word ", count: 40) + "|"
        let (storage, manager, _) = layout(md)
        var heights: [CGFloat] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, used, _, _, _ in
            heights.append(used.height)
        }
        // The text's very last line has no line spacing under it.
        #expect(heights.count > 6 && Set(heights.dropLast()).count == 1, "line heights \(heights) in \(storage.string.debugDescription)")
    }

    /// Columns are sized by content: a column of long text gets more room than one of short words, every
    /// column gets its longest word and its header, and the widths fill the column.
    @Test func tableColumnsAreSizedByContent() {
        let font = NSFont.systemFont(ofSize: 15)
        func t(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: font]) }
        let cells = [[t("Long"), t("Choose the app?")],
                     [t(String(repeating: "a long sentence ", count: 20)), t("Yes")]]
        let widths = ReplyTextBuilder.columnWidths(cells, padding: 12, total: 600)
        #expect(abs(widths.reduce(0, +) - 600) < 0.5)
        #expect(widths[0] > widths[1])
        #expect(widths[1] >= ceil(t("Choose the app?").size().width) + 12)
    }

    /// Every table row but the last has a hairline under it (ADR 0087), as bright where two cells meet as within a
    /// cell. Its cells' bottom border goes through `fillBackgroundRectArray`, which the reply's layout manager left
    /// empty (it draws the selection itself), so no line was ever drawn.
    @Test(arguments: [640, 611, 500, 437.5], [1, 2]) func tableRowsHaveHairlinesBetweenThem(width: CGFloat, scale: CGFloat) throws {
        var style = style
        style.columnWidth = width
        let view = ReplyNSTextView()
        view.replyLayout?.style = style
        view.appearance = NSAppearance(named: .darkAqua)
        view.drawsBackground = true
        view.backgroundColor = .black
        view.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        let md = "| Name | Kind |\n|---|---|\n| alpha | one |\n| beta | two |"
        view.textStorage?.setAttributedString(ReplyTextBuilder.attributed(MarkdownBlocks.parse(md), style: style))
        let layout = try #require(view.layoutManager), storage = try #require(view.textStorage)
        layout.ensureLayout(for: try #require(view.textContainer))
        // At a set scale, not the display's: cells meet at different pixels on a 1x and a 2x display.
        let shown = NSRect(x: 0, y: 0, width: width.rounded(.down), height: 400)  // whole pixels at either scale
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(shown.width * scale), pixelsHigh: Int(400 * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = shown.size
        view.cacheDisplay(in: shown, to: bitmap)
        func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0
        }
        // Where a cell's text line is.
        func line(_ text: String) -> NSRect {
            layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: (storage.string as NSString).range(of: text).location),
                                        effectiveRange: nil)
        }
        // The lit rows of pixels between two rows' text, across the table's whole width.
        func rule(between above: String, and below: String) -> [CGFloat] {
            stride(from: line(above).maxY, to: line(below).minY, by: 1 / scale).filter { brightness(width / 2, $0) > 0.02 }
        }
        for (above, below) in [("Name", "alpha"), ("alpha", "beta")] {
            let ys = rule(between: above, and: below)
            #expect(ys.count == Int(scale), "a line 1 pt thick under \(above)'s row")
            for y in ys {
                let across = stride(from: 1, to: width - 2, by: 1 / scale).map { brightness($0, y) }
                #expect((across.max() ?? 0) - (across.min() ?? 0) < 0.01, "even across \(above)'s row, where cells meet too")
            }
        }
        let below = line("beta")
        #expect(stride(from: below.maxY, to: below.maxY + 3 * style.tableCellPadding, by: 1 / scale)
            .allSatisfy { brightness(width / 2, $0) < 0.02 }, "none under the last row")
    }

    /// TextKit gives the text's first paragraph no spacing before it, and a code block keeps its card's padding and
    /// label there: a reply starting with one had its card's top cut off.
    @Test func aReplyStartingWithCodeHasItsWholeCard() throws {
        for md in ["```swift\nlet x = 1\nlet y = 2\n```\n\nAfter.", "```\nplain\n```"] {
            let (storage, layout, container) = layout(md)
            layout.style = style
            let card = try #require(layout.codeCards().first).rect
            #expect(storage.length > 0)
            #expect(card.minY >= 0, "card starts at \(card.minY) in \(md.debugDescription)")
            let height = ReplyTextCache.height(ReplyTextCache.document(MarkdownBlocks.parse(md), style: style), width: width)
            // Measured to its last line, which the room above the card moves down.
            let last = layout.lineFragmentUsedRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
            #expect(height >= last.maxY, "height \(height), last line to \(last.maxY)")
            #expect(ceil(layout.usedRect(for: container).maxY) == height)
        }
        // Only a code block's: a heading's spacing before it stays off at the top.
        let (storage, layout, _) = layout("## Title\n\nText.")
        #expect(try firstLineTop(of: "Title", storage, layout) == 0)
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

    /// A reply's text view in a window, showing `markdown`'s document, `width` wide.
    private func shownReply(_ markdown: String) -> (NSWindow, ReplyNSTextView, ReplyTextCache.Document) {
        let doc = ReplyTextCache.document(MarkdownBlocks.parse(markdown), style: style)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = ReplyNSTextView()
        view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        window.contentView?.addSubview(view)
        view.textStorage?.setAttributedString(doc.text)
        view.document = doc
        doc.view = view
        window.layoutIfNeeded()
        return (window, view, doc)
    }

    /// `heightInView` lays a shown reply out at the width it's measured at. A view that doesn't get that width (the
    /// transcript's column only passed through it) wraps its text at its own width again in its next layout pass: it
    /// stayed wrapped at the measured width, drawn over the old picture where its new lines fell.
    @Test func aShownReplyMeasuredAtAWidthItDoesntGetWrapsAtItsOwn() {
        let (window, view, doc) = shownReply("A reply measured at a width its view never gets, " + String(repeating: "wrapping onto more lines ", count: 12))
        let container = view.textContainer!
        #expect(ReplyTextCache.heightInView(doc, width: 98) > ReplyTextCache.height(doc, width: width))
        #expect(container.size.width == 98)
        window.layoutIfNeeded()
        #expect(container.size.width == width)
    }

    /// The view that gets the width its reply was measured at keeps that layout: one TextKit layout per visible reply per
    /// frame of a live resize (ADR 0159).
    @Test func aShownReplyMeasuredAtTheWidthItGetsIsLaidOutOnce() {
        let (window, view, doc) = shownReply("A reply measured at the width its view gets next, " + String(repeating: "wrapping onto more lines ", count: 12))
        let counter = LayoutInvalidations()
        view.layoutManager?.delegate = counter
        _ = ReplyTextCache.heightInView(doc, width: 520)
        let after = counter.count
        view.setFrameSize(NSSize(width: 520, height: view.frame.height))
        window.layoutIfNeeded()
        #expect(view.textContainer!.size.width == 520)
        #expect(counter.count == after)
    }

    private final class LayoutInvalidations: NSObject, NSLayoutManagerDelegate {
        var count = 0
        func layoutManagerDidInvalidateLayout(_ sender: NSLayoutManager) { count += 1 }
    }

    // MARK: Selection and Copy (ADR 0083)

    /// A streaming reply's new text is under a mask, which goes with the row, or at once when motion is reduced.
    @Test func newTextFadesInUnderAMaskThatGoesWithTheRow() throws {
        let (window, view, doc) = shownReply("A reply that is already there.")
        defer { window.close() }
        let length = doc.text.length, spring = Theme.default.spring
        func grow(from old: Int, animates: Bool = true) {
            view.textChanged(from: old, to: length, first: false, streams: true, animates: animates, spring: spring, text: doc.text)
        }
        #expect(view.layer?.mask == nil)
        grow(from: length - 6)
        let mask = try #require(view.layer?.mask)
        // The settled text, and a layer for each group of three characters.
        #expect(mask.sublayers?.count == 3)
        #expect(mask.sublayers?.dropFirst().allSatisfy { $0.animation(forKey: "fade") != nil } == true)
        view.startRow()
        #expect(view.layer?.mask == nil)
        grow(from: length - 6)
        #expect(view.layer?.mask != nil)
        grow(from: length - 6, animates: false)
        #expect(view.layer?.mask == nil)
    }

    /// Copy and Run show on the code card under the pointer: Run only for a shell block, where something can run it.
    @Test func codeButtonsShowOnTheCardUnderThePointer() throws {
        let (window, view, _) = shownReply("Some prose first.\n\n```bash\nls -la\n```\n\nMore prose.\n\n```swift\nlet a = 1\n```")
        defer { window.close() }
        view.replyLayout?.style = style
        var ran: [String] = []
        view.quoteActions.runShell = { ran.append($0) }
        func move(to point: NSPoint) throws {
            view.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        var stack: NSStackView? { view.subviews.compactMap { $0 as? NSStackView }.first { !$0.isHidden } }
        let cards = try #require(view.replyLayout).codeCards()
        try #require(cards.count == 2)
        try move(to: NSPoint(x: cards[0].rect.midX, y: cards[0].rect.midY))
        let shown = try #require(stack)
        #expect(cards[0].rect.contains(shown.frame))
        let buttons = shown.arrangedSubviews.compactMap { $0 as? NSButton }
        #expect(buttons.map(\.isHidden) == [false, false])
        buttons[0].performClick(nil)
        #expect(ran == ["ls -la"])
        try move(to: NSPoint(x: cards[1].rect.midX, y: cards[1].rect.midY))
        #expect(buttons.map(\.isHidden) == [true, false], "Swift doesn't run")
        try move(to: NSPoint(x: 5, y: 2))
        #expect(stack == nil)
    }

    private func copy(_ markdown: String, select: ((NSString) -> NSRange)? = nil) -> ReplyClipboard.Copy {
        let blocks = MarkdownBlocks.parse(markdown)
        let text = ReplyTextBuilder.attributed(blocks, style: style)
        let range = select?(text.string as NSString) ?? NSRange(location: 0, length: text.length)
        return ReplyClipboard.render(text, blocks: blocks, range: range)
    }

    @Test func listMarkersAreDrawnNotText() {
        let (storage, _, _) = layout("- one\n- two\n\n1. first\n2. second")
        #expect(!storage.string.contains("•"))
        #expect(!storage.string.contains("1."))
        #expect(storage.string == "one\ntwo\nfirst\nsecond")
    }

    @Test func copyWritesListsAsListsAndKeepsInlineStyles() {
        let c = copy("Here is what stood out:\n\n- **Recent commits** are fixes\n- `jira.md` is a scratchpad\n  - nested [link](https://example.com)\n\nDone.")
        #expect(c.html == "<meta charset=\"utf-8\"><p>Here is what stood out:</p>"
                + "<ul><li><strong>Recent commits</strong> are fixes</li><li><code>jira.md</code> is a scratchpad"
                + "<ul><li>nested <a href=\"https://example.com\">link</a></li></ul></li></ul><p>Done.</p>")
        #expect(c.markdown == "Here is what stood out:\n\n- **Recent commits** are fixes\n- `jira.md` is a scratchpad\n  - nested [link](https://example.com)\n\nDone.")
    }

    @Test func copyWritesOrderedListsCodeAndTables() {
        let c = copy("3. third\n4. fourth\n\n```swift\nlet x = 1 < 2\n```\n\n| A | B |\n|---|---|\n| `one` | two |")
        #expect(c.html.contains("<ol start=\"3\"><li>third</li><li>fourth</li></ol>"))
        #expect(c.html.contains("<pre><code>let x = 1 &lt; 2</code></pre>"))
        #expect(c.html.contains("<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td><code>one</code></td><td>two</td></tr></tbody></table>"))
        #expect(c.markdown == "3. third\n4. fourth\n\n```swift\nlet x = 1 < 2\n```\n\n| A | B |\n|---|---|\n| `one` | two |")
    }

    @Test func copyOfPartOfAParagraphIsJustThatText() {
        let c = copy("Not a ton, honestly. Here is **what** stood out.") { $0.range(of: "Here is what") }
        #expect(c.markdown == "Here is **what**")
        #expect(c.html == "<meta charset=\"utf-8\"><p>Here is <strong>what</strong></p>")
    }

    @Test func theSelectionIsDrawnAroundTextNotGapsOrMarkers() throws {
        let (storage, layout, _) = layout("A paragraph.\n\n- First bullet\n- Second bullet")
        let rects = layout.selectionRects(NSRange(location: 0, length: storage.length))
        #expect(rects.count == 3)
        // Bullet lines start at the text, past the drawn marker.
        let bullet = try #require(rects.last)
        #expect(bullet.minX > 8)
        // Nothing fills the gap between the paragraph and the list.
        let gapTop = rects[0].maxY, gapBottom = rects[1].minY
        #expect(gapBottom - gapTop >= style.blockSpacing - style.lineSpacing - 1)
        // Lines end at their last glyph, not the column's edge.
        #expect(rects[0].maxX < width / 2)
    }

    // MARK: Inline code (ADR 0084)

    /// A code span that wraps gets one chip per line, each around its glyphs: the first ends at its last glyph,
    /// not at the column's edge.
    @Test func aWrappedCodeSpanHasAChipPerLineAroundItsGlyphs() throws {
        let markdown = "Short `abc defghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghij` end."
        let storage = NSTextStorage(attributedString: ReplyTextBuilder.attributed(MarkdownBlocks.parse(markdown), style: style))
        let layout = ReplyLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let code = (storage.string as NSString).range(of: "abc defghij")
        var span = NSRange()
        _ = storage.attribute(.replyInlineCode, at: code.location, longestEffectiveRange: &span, in: NSRange(location: 0, length: storage.length))
        let rects = layout.glyphRects(span, trimmingSpaces: true)
        #expect(rects.count >= 2)
        let first = try #require(rects.first)
        #expect(first.minX + first.width < 200, "the first line's chip runs to \(first.minX + first.width)")
    }

    @Test func inlineCodeIsAStepSmallerThanItsText() {
        #expect(ReplyTextBuilder.inlineCodeSize(15) == 13.5)
        let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse("a `b` c"), style: style)
        let at = (text.string as NSString).range(of: "b").location
        #expect((text.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.pointSize == ReplyTextBuilder.inlineCodeSize(style.prose))
    }

    /// Lists sit a gutter in from the paragraph edge per level (ADR 0085), wrapped lines hang under the text.
    @Test func listsAreIndentedAGutterPerLevel() throws {
        let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse("Para.\n\n- one\n  - two"), style: style)
        func indent(_ word: String) throws -> (first: CGFloat, head: CGFloat) {
            let at = (text.string as NSString).range(of: word).location
            let p = try #require(text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)
            return (p.firstLineHeadIndent, p.headIndent)
        }
        #expect(try indent("Para").first == 0)
        #expect(try indent("one") == (style.listIndent, style.listIndent))
        #expect(try indent("two") == (2 * style.listIndent, 2 * style.listIndent))
    }

    /// Lists are tight inside and stand apart outside (ADR 0085).
    @Test func listItemsAreCloserThanBlocksAndTheListStandsApart() throws {
        let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse("Intro.\n\n- one `x`\n- two\n\nAfter."), style: style)
        func spacing(_ word: String) throws -> CGFloat {
            let at = (text.string as NSString).range(of: word).location
            return try #require(text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle).paragraphSpacing
        }
        let block = style.blockSpacing - style.lineSpacing
        #expect(try spacing("Intro") == block)
        #expect(try spacing("one") == style.tight)
        #expect(try spacing("two") == block + style.gap)
        #expect(try spacing("After") == 0)
    }
}
