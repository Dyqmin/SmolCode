import AppKit
import Layouts

/// The reply's text view: read-only, selectable, no scroll view of its own (scrolling goes to the transcript).
final class ReplyNSTextView: NSTextView {
    convenience init() {
        let storage = NSTextStorage()
        let layout = ReplyLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        wantsLayer = true  // the fade's mask (ADR 0138)
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        // The layout manager draws the selection (`ReplyLayoutManager.selectionRects`).
        selectedTextAttributes = [.backgroundColor: NSColor.clear]
        setAccessibilityRole(.staticText)
    }

    var replyLayout: ReplyLayoutManager? { layoutManager as? ReplyLayoutManager }

    /// The text wraps at the view's own width. `ReplyTextCache.heightInView` lays a shown reply out at the width the
    /// transcript measures it at, which the view normally gets in the same layout pass; when it didn't (the column only
    /// passed through that width), the text stayed wrapped at it in the wider view, redrawn only where its new lines fell.
    override func layout() {
        super.layout()
        guard let container = textContainer, bounds.width > 0, abs(container.size.width - bounds.width) > 0.5 else { return }
        container.size = NSSize(width: bounds.width, height: container.size.height)
        needsDisplay = true
        fading.laidOut(in: self)
    }

    // MARK: Code card buttons (ADR 0152)

    /// Made at the first hover: most replies never show them.
    private var codeButtons: ReplyCodeButtons?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["codeCards"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["codeCards": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let origin = textContainerOrigin
        let card = replyLayout?.codeCards().first { $0.rect.offsetBy(dx: origin.x, dy: origin.y).contains(point) }
        guard let card else { codeButtons?.hide(); return }
        let buttons = codeButtons ?? {
            let b = ReplyCodeButtons()
            addSubview(b)
            codeButtons = b
            return b
        }()
        buttons.show(on: card.range, label: card.label, rect: card.rect.offsetBy(dx: origin.x, dy: origin.y),
                     inset: replyLayout?.style?.gap ?? 4, runs: quoteActions.runShell != nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        codeButtons?.hide()
    }

    /// Claude links files as `[name](relative/or/absolute/path)`: those open in the Files panel (ADR 0141).
    override func clicked(onLink link: Any, at charIndex: Int) {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        if let url, quoteActions.openLink?(url) == true { return }
        super.clicked(onLink: link, at: charIndex)
    }

    // MARK: Fading in (ADR 0138)

    /// The mask the newest characters fade in under.
    private let fading = ReplyFadeMask()

    /// The text went from `old` to `new` characters (`ReplyFadeMask.textChanged`).
    func textChanged(from old: Int, to new: Int, first: Bool, streams: Bool, animates: Bool, spring: SpringToken,
                     text: NSAttributedString) {
        fading.textChanged(from: old, to: new, first: first, streams: streams, animates: animates, spring: spring, text: text, in: self)
    }

    /// A resize doesn't scroll the transcript. NSTextView keeps its selection in view as it's resized (the insertion
    /// point, at the reply's start, when nothing is selected), so a column change (the sidebar or the environment card
    /// shown or hidden) moved the transcript 20–50 pt off its end, or off the row being read, after the table had put
    /// it back.
    private var resizing = false

    override func setFrameSize(_ newSize: NSSize) {
        let was = resizing
        resizing = true
        super.setFrameSize(newSize)
        resizing = was
        fading.laidOut(in: self)
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        resizing ? false : super.scrollToVisible(rect)
    }

    /// What's shown: Copy writes its blocks' structure, not the drawn text.
    var document: ReplyTextCache.Document?

    /// The view's own invalidation covers full-width line rects; the drawn selection can sit anywhere in them.
    /// Only when a selection was or is drawn: marking the whole view makes the layout manager lay out all of it, and
    /// setting a new reply's text resets an empty selection (most of a fresh row's cost while scrolling).
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let hadSelection = selectedRanges.contains { $0.rangeValue.length > 0 }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if hadSelection || ranges.contains(where: { $0.rangeValue.length > 0 }) { needsDisplay = true }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    /// The cell shows another row: nothing of the one before stays but the view.
    func startRow() {
        endSelection()
        codeButtons?.hide()
        fading.end(in: self)
    }

    /// Copy (and dragging the selection out) writes HTML and Markdown built from the reply's blocks, like the
    /// desktop app: lists stay lists and code stays code wherever it's pasted (ADR 0083).
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.html, .string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let document, let storage = textStorage else { return super.writeSelection(to: pboard, types: types) }
        let range = selectedRange()
        guard range.length > 0 else { return false }
        let copy = ReplyClipboard.render(storage, blocks: document.blocks, range: range)
        pboard.declareTypes([.html, .string], owner: nil)
        pboard.setString(copy.html, forType: .html)
        pboard.setString(copy.markdown, forType: .string)
        return true
    }

    /// Quote and Ask in Side Chat (ADR 0110), set by `ReplyTextView`.
    var quoteActions = ReplyQuoteActions()

    /// Only what makes sense on read-only text: Quote and Ask in Side Chat (with a selection), Copy and Select All.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        // A link to a file (ADR 0141): its file's items first, like a token's.
        if let path = linkedFile(at: event), let action = quoteActions.fileAction {
            for item in FileMentionAction.menuItems({ action(path, $0) }) { menu.addItem(item) }
            menu.addItem(.separator())
        }
        if quoteActions.quote != nil {
            menu.addItem(withTitle: "Quote", action: #selector(quoteSelection(_:)), keyEquivalent: "")
        }
        if quoteActions.askInSideChat != nil {
            menu.addItem(withTitle: "Ask in Side Chat", action: #selector(askInSideChat(_:)), keyEquivalent: "")
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    private func linkedFile(at event: NSEvent) -> String? {
        guard let resolve = quoteActions.linkedFile, let storage = textStorage, storage.length > 0 else { return nil }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard index < storage.length else { return nil }
        let link = storage.attribute(.link, at: index, effectiveRange: nil)
        guard let url = (link as? URL) ?? (link as? String).flatMap({ URL(string: $0) }) else { return nil }
        return resolve(url)
    }

    /// The selected text, plain (`QuoteText` drops what the layout added).
    private var selectedPlainText: String? {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return nil }
        let text = QuoteText.clean((storage.string as NSString).substring(with: range))
        return text.isEmpty ? nil : text
    }

    @objc func quoteSelection(_ sender: Any?) {
        if let text = selectedPlainText { quoteActions.quote?(text) }
    }

    @objc func askInSideChat(_ sender: Any?) {
        if let text = selectedPlainText { quoteActions.askInSideChat?(text) }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(quoteSelection(_:)) || item.action == #selector(askInSideChat(_:)) {
            return selectedPlainText != nil
        }
        return super.validateMenuItem(item)
    }

    /// A click elsewhere in the transcript clears this reply's selection, as in a single document.
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        needsDisplay = true
        return super.resignFirstResponder()
    }
}

extension NSTextView {
    /// Drops the selection, and the keyboard focus that goes with it.
    func endSelection() {
        if let window, window.firstResponder === self { window.makeFirstResponder(nil) }
        if selectedRanges.contains(where: { $0.rangeValue.length > 0 }) { setSelectedRange(NSRange(location: 0, length: 0)) }
    }
}
