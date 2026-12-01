import AppKit
import Highlighting
import Layouts
import ReadModel
import SwiftUI

/// The diff view's rows in an `NSTableView` (ADR 0071). Diff lines are drawn by a small AppKit cell and their
/// height is arithmetic (monospaced characters per line), so neither layout nor memory grows with the number
/// of lines: only the visible cells exist, and they're reused. The few other rows (file headers, notes,
/// comments, the editor) are SwiftUI views in hosting cells, measured once.
///
/// A `LazyVStack` kept every row it had built (about 800 MB after scrolling through 8,000 lines), and a
/// SwiftUI `List` measured every row up front; both were tried in the smoke test.
struct DiffTable: NSViewRepresentable {
    let rows: [DiffRow]
    let insets: FloatingInsets
    let focus: String?
    /// The SwiftUI view for a row that isn't a diff line (environment included).
    let hosted: (DiffRow) -> AnyView
    /// Opens the comment editor under a line.
    let comment: (_ path: String, _ line: DiffLine, _ anchor: String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.gridStyleMask = []
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Changes")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        context.coordinator.table = table
        update(scroll, context.coordinator, first: true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        update(scroll, context.coordinator, first: false)
    }

    private func update(_ scroll: NSScrollView, _ c: Coordinator, first: Bool) {
        c.hosted = hosted
        c.comment = comment
        if first || c.insets != insets {
            c.insets = insets
            scroll.contentInsets = NSEdgeInsets(top: insets.safeTop + insets.top + 12, left: 0, bottom: insets.bottom + 12, right: 0)
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: insets.bottom, right: 0)
        }
        c.setRows(rows)
        if let focus, focus != c.focused {
            c.focused = focus
            DispatchQueue.main.async { c.scroll(to: focus) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: NSTableView?
        var insets = FloatingInsets()
        var hosted: (DiffRow) -> AnyView = { _ in AnyView(EmptyView()) }
        var comment: (String, DiffLine, String) -> Void = { _, _, _ in }
        var focused: String?
        private var rows: [DiffRow] = []
        private var signature: [String] = []
        /// Heights of hosted rows at `measuredWidth`, by row id and content.
        private var hostedHeights: [String: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0
        private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
        /// Highlighted lines per edit (old snippet, new snippet), computed off the main thread on first show.
        private var highlighted: [String: (old: [NSAttributedString], new: [NSAttributedString])] = [:]
        private var highlighting: Set<String> = []

        func setRows(_ new: [DiffRow]) {
            let sig = new.map(\.signature)
            guard sig != signature else { rows = new; return }
            let wasEmpty = rows.isEmpty
            rows = new
            signature = sig
            guard let table else { return }
            // Keep the scroll position: reloads happen when a comment is added or a file folds.
            let origin = table.enclosingScrollView?.contentView.bounds.origin
            table.reloadData()
            if !wasEmpty, let origin { table.enclosingScrollView?.contentView.scroll(to: origin) }
        }

        func scroll(to id: String) {
            guard let table, let index = rows.firstIndex(where: { $0.id == id }) else { return }
            let rect = table.rect(ofRow: index)
            let clip = table.enclosingScrollView?.contentView
            let visible = clip?.bounds.height ?? 0
            clip?.scroll(to: NSPoint(x: 0, y: max(rect.midY - visible / 2, -(table.enclosingScrollView?.contentInsets.top ?? 0))))
            table.enclosingScrollView?.reflectScrolledClipView(clip!)
        }

        // MARK: Data source and heights

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        private var width: CGFloat { table?.tableColumns.first?.width ?? 800 }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let r = rows[row]
            if case .line(_, let edit, let index) = r.kind {
                return DiffLineCell.height(edit.lines[index].text, numbered: edit.startLine != nil, width: width)
            }
            if abs(width - measuredWidth) > 0.5 { hostedHeights.removeAll(); measuredWidth = width }
            if let h = hostedHeights[r.signature] { return h }
            sizer.rootView = hosted(r)
            let h = max(ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height), 1)
            hostedHeights[r.signature] = h
            return h
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let table, table.numberOfRows > 0 else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let r = rows[row]
            if case .line(let path, let edit, let index) = r.kind {
                let id = NSUserInterfaceItemIdentifier("line")
                let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DiffLineCell ?? DiffLineCell(identifier: id)
                let line = edit.lines[index]
                cell.configure(line: line, text: text(edit, index: index, path: path),
                               numbered: edit.startLine != nil, failed: edit.failed) { [weak self] in
                    self?.comment(path, line, r.id)
                }
                return cell
            }
            let id = NSUserInterfaceItemIdentifier("host")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? HostingCell ?? HostingCell(identifier: id)
            cell.set(hosted(r))
            return cell
        }

        // MARK: Highlighting

        /// The line's colored text if its edit is highlighted already; else plain, and highlighting starts.
        private func text(_ edit: FileEdit, index: Int, path: String) -> NSAttributedString {
            let line = edit.lines[index]
            if let colored = highlighted[edit.id] {
                let source = line.kind == .removed ? colored.old : colored.new
                if source.indices.contains(line.index) { return source[line.index] }
            } else if let language = CodeLanguage(path: path), !highlighting.contains(edit.id) {
                highlighting.insert(edit.id)
                let (id, old, new) = (edit.id, edit.oldText, edit.newText)
                Task { [weak self] in
                    let spans = await Task.detached(priority: .utility) {
                        (Highlighter.shared.spans(for: old, language: language), Highlighter.shared.spans(for: new, language: language))
                    }.value
                    let font = DiffLineCell.font
                    self?.highlightingFinished(id, (SyntaxHighlighting.nsLines(old, spans: spans.0, font: font),
                                                    SyntaxHighlighting.nsLines(new, spans: spans.1, font: font)))
                }
            }
            return NSAttributedString(string: line.text, attributes: [.font: DiffLineCell.font, .foregroundColor: NSColor.labelColor])
        }

        private func highlightingFinished(_ id: String, _ result: (old: [NSAttributedString], new: [NSAttributedString])) {
            highlighted[id] = result
            guard let table else { return }
            let visible = table.rows(in: table.visibleRect)
            let indexes = IndexSet((visible.lowerBound..<visible.upperBound).filter { i in
                guard i < rows.count, case .line(_, let edit, _) = rows[i].kind else { return false }
                return edit.id == id
            })
            if !indexes.isEmpty { table.reloadData(forRowIndexes: indexes, columnIndexes: [0]) }
        }
    }
}

extension DiffRow {
    /// Identity plus anything that changes a hosted row's look (a fold, a comment's text).
    var signature: String {
        switch kind {
        case .file(let change): id + "|" + String(change.edits.count)
        case .comment(let c): id + "|" + c.text
        default: id
        }
    }
}

/// One diff line, drawn directly: line numbers, marker and code, wrapped by character. The pointer over it
/// shows a `+` over the numbers; clicking the numbers (or the `+`, or "Comment on This Line" in the context
/// menu or VoiceOver's actions) opens a comment editor under it.
final class DiffLineCell: NSView {
    static let font = NSFont.uiMono(size: 12)  // raw: the diff's line size (visual-design.md)
    static let lineHeight: CGFloat = ceil(font.ascender - font.descender + font.leading) + 2
    static let charWidth: CGFloat = ("M" as NSString).size(withAttributes: [.font: font]).width
    static let numberWidth: CGFloat = 36
    static let readingWidth: CGFloat = 960
    static let margin: CGFloat = 24

    private var line = DiffLine(kind: .context, text: "")
    private var text = NSAttributedString()
    private var numbered = false
    private var failed = false
    private var onComment: () -> Void = {}
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        updateTrackingAreas()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func configure(line: DiffLine, text: NSAttributedString, numbered: Bool, failed: Bool, comment: @escaping () -> Void) {
        self.line = line
        self.text = text
        self.numbered = numbered
        self.failed = failed
        onComment = comment
        hovering = false
        needsDisplay = true
    }

    // MARK: Geometry (shared with the height computation)

    /// The reading column inside a row of `width`: at most 960 pt, centered, with 24 pt margins.
    private static func column(_ width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let w = min(width - 2 * margin, readingWidth)
        return ((width - w) / 2, max(w, 100))
    }

    private static func gutter(numbered: Bool) -> CGFloat { 12 + (numbered ? 2 * numberWidth + 8 : 0) }
    private static func textX(numbered: Bool) -> CGFloat { gutter(numbered: numbered) + 18 }

    static func height(_ text: String, numbered: Bool, width: CGFloat) -> CGFloat {
        let available = column(width).width - textX(numbered: numbered) - 12
        let columns = max(1, Int(available / charWidth))
        let count = text.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let lines = max(1, (count + columns - 1) / columns)
        return CGFloat(lines) * (lineHeight - 2) + 2
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let (x0, w) = Self.column(bounds.width)
        let rect = NSRect(x: x0, y: 0, width: w, height: bounds.height)
        background.setFill()
        rect.fill()
        let alpha: CGFloat = failed ? 0.6 : 1
        let small: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor.withAlphaComponent(0.85 * alpha)]
        if numbered {
            for (i, n) in [line.oldNumber, line.newNumber].enumerated() {
                guard let n else { continue }
                let s = String(n) as NSString
                let size = s.size(withAttributes: small)
                s.draw(at: NSPoint(x: x0 + 12 + CGFloat(i + 1) * Self.numberWidth - size.width, y: 1), withAttributes: small)
            }
        }
        if hovering { drawPlus(at: NSPoint(x: x0 + (numbered ? 12 : 0), y: 1)) }
        let marker: (String, NSColor) = switch line.kind {
        case .added: ("+", .systemGreen)
        case .removed: ("−", .systemRed)
        case .context: (" ", .secondaryLabelColor)
        }
        (marker.0 as NSString).draw(at: NSPoint(x: x0 + Self.gutter(numbered: numbered), y: 1),
                                    withAttributes: [.font: Self.font, .foregroundColor: marker.1.withAlphaComponent(alpha)])
        let tx = x0 + Self.textX(numbered: numbered)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        let body = NSMutableAttributedString(attributedString: text)
        body.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: body.length))
        if failed { body.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: body.length)) }
        body.draw(with: NSRect(x: tx, y: 1, width: x0 + w - tx - 12, height: bounds.height),
                  options: [.usesLineFragmentOrigin], context: nil)
    }

    private var background: NSColor {
        switch line.kind {
        case .added: NSColor.systemGreen.withAlphaComponent(0.12)
        case .removed: NSColor.systemRed.withAlphaComponent(0.12)
        case .context: NSColor.labelColor.withAlphaComponent(0.03)
        }
    }

    private func drawPlus(at p: NSPoint) {
        let badge = NSRect(x: p.x, y: p.y, width: 18, height: Self.lineHeight - 3)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        let plus = "+" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.ui(size: 12, weight: .bold), .foregroundColor: NSColor.white]  // raw: the diff's comment marker, as before
        let size = plus.size(withAttributes: attrs)
        plus.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attrs)
    }

    // MARK: Pointer, menu, accessibility

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let (x0, _) = Self.column(bounds.width)
        if p.x >= x0, p.x < x0 + Self.gutter(numbered: numbered) + 10 { onComment() } else { super.mouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Comment on This Line", action: #selector(commentAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Line", action: #selector(copyLine), keyEquivalent: "").target = self
        return menu
    }

    @objc private func commentAction() { onComment() }

    @objc private func copyLine() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line.text, forType: .string)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
        let kind = switch line.kind { case .added: "added"; case .removed: "removed"; case .context: "" }
        return [kind, (line.newNumber ?? line.oldNumber).map { "line \($0)" }, line.text]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Comment") { [weak self] in self?.onComment(); return true }]
    }
}
