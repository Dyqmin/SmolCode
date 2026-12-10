import AppKit
import Files
import Git
import Layouts
import SwiftUI

/// The Files panel's tree (ADR 0112): an `NSOutlineView` over `FileTree`, so only visible rows exist and a
/// folder's children are looked up when it opens. While the filter has text it shows the matches as a flat list,
/// matched letters in bold. Clicking a file opens it; clicking a folder opens or closes it. The tree's selection
/// is only what was chosen in it: selecting a tab doesn't move it or scroll the tree (ADR 0113).
struct FileOutline: NSViewRepresentable {
    let files: FilesModel
    /// Attach as Context on a file (ADR 0141); nil without a Session to attach to.
    var onAttach: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(files: files) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FileOutlineView()
        outline.headerView = nil
        outline.style = .sourceList
        // The source list's selection is a blue effect view that skips `drawSelection`; `FileRowView` draws its own.
        outline.selectionHighlightStyle = .none
        outline.backgroundColor = .clear  // on the panel's own surface, not the source list's
        // Not `.default`: that follows the system's sidebar icon size (32 pt rows at Large).
        outline.rowSizeStyle = .custom
        outline.rowHeight = 24  // raw: a JetBrains New UI tree row
        outline.intercellSpacing.height = 0  // rows 24 pt apart, no gap between them
        outline.indentationPerLevel = context.environment.theme.spacing.m
        outline.autoresizesOutlineColumn = false
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.action = #selector(Coordinator.clicked)
        outline.menu = context.coordinator.menu
        outline.setAccessibilityLabel("Files")
        context.coordinator.outline = outline

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = outline
        outline.watchScrolling()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // The code theme's tone may differ from the window's (ADR 0126).
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        context.coordinator.onAttach = onAttach
        context.coordinator.setStyle(FileRowView.Style(theme: context.environment.theme))
        context.coordinator.update()
    }

    /// A row: a folder or file of the tree. Kept small: with every folder open a large repo has one per path.
    class Node: NSObject {
        let entry: FileTree.Entry
        var children: [Node]?
        var match: FuzzyMatch.Result? { nil }

        init(entry: FileTree.Entry) { self.entry = entry }
    }

    /// A row of the filter's matches.
    final class MatchNode: Node {
        private let result: FuzzyMatch.Result
        override var match: FuzzyMatch.Result? { result }

        init(_ result: FuzzyMatch.Result) {
            self.result = result
            super.init(entry: FileTree.Entry(path: result.path, isFolder: false))
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let files: FilesModel
        var onAttach: ((String) -> Void)?
        weak var outline: NSOutlineView?
        private var roots: [Node] = []
        private var shown: (generation: Int, results: [FuzzyMatch.Result], folder: URL?) = (-1, [], nil)
        private var shownMarks = 0
        private var restoring = false
        /// The path last chosen in the tree, selected again when the rows are rebuilt.
        private var chosen: String?
        private var style: FileRowView.Style?
        lazy var menu: NSMenu = {
            let menu = NSMenu()
            menu.delegate = self
            return menu
        }()

        init(files: FilesModel) { self.files = files }

        /// Rebuilds the rows when the listing or the matches change; keeps open folders open.
        func update() {
            guard let outline else { return }
            let filtering = !files.query.isEmpty
            if shownMarks != files.marksGeneration {
                shownMarks = files.marksGeneration
                // New git marks: the rows on screen show them again; the others get theirs when they're made.
                outline.enumerateAvailableRowViews { row, index in
                    guard let cell = row.view(atColumn: 0) as? FileCell, let node = outline.item(atRow: index) as? Node else { return }
                    cell.configure(node, mark: node.entry.isFolder ? files.folderMark(node.entry.path) : files.mark(node.entry.path))
                }
            }
            if shown.generation == files.generation, shown.folder == files.folder, shown.results == files.results { return }
            shown = (files.generation, files.results, files.folder)
            if filtering {
                roots = files.results.map(MatchNode.init)
            } else {
                roots = (files.tree?.children(of: "") ?? []).map { Node(entry: $0) }
            }
            restoring = true
            outline.reloadData()
            if !filtering { expandSaved(roots) }
            restoreChosen()
            restoring = false
        }

        /// The rows' text size and selection and hover colors, from the theme; redraws the rows when they change.
        func setStyle(_ new: FileRowView.Style) {
            guard new != style else { return }
            style = new
            outline?.enumerateAvailableRowViews { row, _ in (row as? FileRowView)?.style = new }
        }

        private func expandSaved(_ nodes: [Node]) {
            for node in nodes where node.entry.isFolder && files.expanded.contains(node.entry.path) {
                outline?.expandItem(node)
                expandSaved(node.children ?? [])
            }
        }

        /// Selects the chosen row again after a rebuild, without scrolling to it.
        private func restoreChosen() {
            guard let outline else { return }
            if let chosen, let row = rowOf(chosen) {
                outline.selectRowIndexes([row], byExtendingSelection: false)
            } else {
                outline.deselectAll(nil)
            }
        }

        /// Moving the selection (arrow keys, VoiceOver) opens the file, like a click.
        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !restoring, let outline, outline.selectedRow >= 0,
                  let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
            chosen = node.entry.path
            if !node.entry.isFolder, files.selected != node.entry.path { files.open(node.entry.path) }
        }

        /// The row showing `path`, if it's made and its folders are open.
        private func rowOf(_ path: String) -> Int? {
            guard let outline, let node = node(path) else { return nil }
            let row = outline.row(forItem: node)
            return row >= 0 ? row : nil
        }

        /// The node made for `path`: down its folders from the top, only through children already made (no
        /// index by path, which would cost a table entry per row).
        private func node(_ path: String) -> Node? {
            if roots.first?.match != nil { return roots.first { $0.entry.path == path } }
            var level = roots
            var start = path.startIndex
            while true {
                let end = path[start...].firstIndex(of: "/") ?? path.endIndex
                let prefix = path[..<end]
                guard let node = level.first(where: { $0.entry.path[...] == prefix }) else { return nil }
                if end == path.endIndex { return node }
                guard let children = node.children else { return nil }
                level = children
                start = path.index(after: end)
            }
        }

        // MARK: Data source

        private func children(_ item: Any?) -> [Node] {
            guard let node = item as? Node else { return roots }
            if node.children == nil {
                node.children = (files.tree?.children(of: node.entry.path) ?? []).map { Node(entry: $0) }
            }
            return node.children ?? []
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item).count }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(item)[index] }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Node)?.entry.isFolder == true && (item as? Node)?.match == nil
        }

        // MARK: Delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let id = NSUserInterfaceItemIdentifier("file")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? FileCell ?? FileCell(identifier: id)
            cell.textSize = style?.textSize ?? NSFont.systemFontSize
            cell.configure(node, mark: node.entry.isFolder ? files.folderMark(node.entry.path) : files.mark(node.entry.path))
            return cell
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            // From the reuse queue: the outline queues every row view scrolled away, so a new one each time
            // would keep one per row ever shown (~20 KB each).
            let row = outlineView.makeView(withIdentifier: FileRowView.reuseID, owner: nil) as? FileRowView ?? FileRowView()
            row.identifier = FileRowView.reuseID
            if let style, row.style != style { row.style = style }
            return row
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !restoring, let node = notification.userInfo?["NSObject"] as? Node else { return }
            files.expanded.insert(node.entry.path)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !restoring, let node = notification.userInfo?["NSObject"] as? Node else { return }
            files.expanded.remove(node.entry.path)
        }

        @objc func clicked() {
            guard let outline, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
            if node.entry.isFolder {
                if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
            } else {
                files.open(node.entry.path)
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
            let path = node.entry.path
            func item(_ title: String, _ action: @escaping () -> Void) {
                menu.addItem(ClosureMenuItem(title: title, action: action))
            }
            if !node.entry.isFolder, let onAttach {
                item("Attach as Context") { onAttach(path) }
                menu.addItem(.separator())
            }
            if !node.entry.isFolder { item("Open") { [files] in files.open(path) } }
            item("Open in Default App") { [files] in files.openInDefaultApp(path) }
            item("Reveal in Finder") { [files] in files.revealInFinder(path) }
            menu.addItem(.separator())
            item("Copy Path") { [files] in files.copyPath(path, relative: false) }
            item("Copy Relative Path") { [files] in files.copyPath(path, relative: true) }
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

/// A tree row: an icon, the name (a match also shows its folder, dimmed), and a dot for git changes.
final class FileCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let dot = NSView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        icon.imageScaling = .scaleNone  // the icons are drawn at their own 16 pt
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3  // raw: a 6 pt dot (visual-design.md, Files panel)
        for view in [icon, label, dot] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Not the cell's `imageView`: the source list would size it by row depth (top-level icons larger).
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),  // raw: the icon column, a 16 pt icon and its margin
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),  // raw: icon-to-name gap
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),  // raw: name-to-dot gap
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),  // raw: the row's trailing inset
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),  // raw: the dot
            dot.heightAnchor.constraint(equalToConstant: 6),  // raw: the dot
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    private var node: FileOutline.Node?
    /// The row's text color and weight while it's selected (`FileRowView` sets it), like the Session list's.
    var selectedText: NSColor? {
        didSet { if selectedText != oldValue { showName() } }
    }
    /// The theme's `type.ui`, like the open files' tabs.
    var textSize = NSFont.systemFontSize {
        didSet { if textSize != oldValue { showName() } }
    }

    func configure(_ node: FileOutline.Node, mark: FileMark?) {
        let entry = node.entry
        self.node = node
        icon.image = entry.isFolder ? FileIcons.folder() : FileIcons.image(for: entry.name)
        showName()
        dot.isHidden = mark == nil
        dot.layer?.backgroundColor = (mark == .added ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        setAccessibilityLabel(entry.name + (mark == .added ? ", new" : mark == .modified ? ", modified" : ""))
    }

    private func showName() {
        guard let node else { return }
        let font = NSFont.ui(size: textSize, weight: selectedText == nil ? .regular : .medium)
        if let match = node.match {
            // The whole name first; only the folder after it gets cut.
            label.lineBreakMode = .byTruncatingTail
            label.attributedStringValue = Self.matchText(match, font: font, color: selectedText, smallSize: textSize - 2)  // raw: the folder a step smaller
        } else {
            label.lineBreakMode = .byTruncatingMiddle
            label.font = font
            label.textColor = selectedText ?? .labelColor
            label.stringValue = node.entry.name
        }
    }

    /// "name  folder/" with the matched letters in bold.
    private static func matchText(_ match: FuzzyMatch.Result, font: NSFont, color: NSColor?, smallSize: CGFloat) -> NSAttributedString {
        let path = match.path as NSString
        let nameStart = path.length - path.lastPathComponent.utf16.count
        let bold = NSFont.ui(size: font.pointSize, weight: .bold)
        let out = NSMutableAttributedString(string: path.lastPathComponent, attributes: [
            .font: font, .foregroundColor: color ?? NSColor.labelColor,
        ])
        for at in match.matched where at >= nameStart {
            out.addAttribute(.font, value: bold, range: NSRange(location: at - nameStart, length: 1))
        }
        if nameStart > 0 {
            out.append(NSAttributedString(string: "  " + path.substring(to: nameStart - 1), attributes: [
                .font: NSFont.ui(size: smallSize),
                .foregroundColor: color?.withAlphaComponent(0.6) ?? NSColor.tertiaryLabelColor,  // raw: dimmed on the selection
            ]))
        }
        return out
    }
}

/// The tree's outline view. It tracks which row is under the pointer itself, so the hover moves when the rows
/// scroll or change under a still pointer (a row's own tracking area only hears the pointer move).
final class FileOutlineView: NSOutlineView {
    private var hoverArea: NSTrackingArea?

    /// Updates the hover when the clip view scrolls.
    func watchScrolling() {
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification,
                                               object: clip)
    }

    @objc private func clipScrolled() { updateHover() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(-1)
    }

    override func layout() {
        super.layout()
        updateHover()  // rows opened, closed or rebuilt
    }

    override func didAdd(_ rowView: NSTableRowView, forRow row: Int) {
        super.didAdd(rowView, forRow: row)
        (rowView as? FileRowView)?.hovering = row == hoveredRow
    }

    private var hoveredRow = -1

    /// The row under the pointer, if the app is active and the pointer is over the tree's visible part.
    func updateHover() {
        guard let window, NSApp.isActive else { return setHovered(-1) }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHovered(visibleRect.contains(point) ? row(at: point) : -1)
    }

    private func setHovered(_ row: Int) {
        hoveredRow = row
        enumerateAvailableRowViews { view, index in (view as? FileRowView)?.hovering = index == row }
    }
}

/// A tree row's background, like a Session row in the sidebar (ShellViews, ADRs 0090, 0097, 0108): the selected row
/// is filled with `palette.selection` (lifted a little on hover) and its text is `onSelection`; any other row gets a
/// faint wash on hover.
final class FileRowView: NSTableRowView {
    static let reuseID = NSUserInterfaceItemIdentifier("fileRow")

    struct Style: Equatable {
        var selection: NSColor
        var onSelection: NSColor
        var hover: NSColor
        var radius: CGFloat
        var inset: CGFloat
        var textSize: CGFloat

        @MainActor init(theme: Theme) {
            selection = NSColor(hex: theme.palette.selection)
            onSelection = NSColor(hex: theme.palette.onSelection)
            hover = CodeTextView.textColor(theme).withAlphaComponent(0.07)  // raw: the Session row's hover wash
            radius = theme.radius.bubble
            inset = theme.spacing.s
            textSize = theme.type.ui
        }
    }

    var style: Style? {
        didSet { needsDisplay = true; updateText() }
    }
    /// Set by `FileOutlineView`, which knows the row under the pointer.
    var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }

    // The cell's text is colored here, not by the system's emphasized style.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override var isSelected: Bool {
        didSet { needsDisplay = true; updateText() }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        updateText()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
    }

    // The outline's highlight style is `.none` (no system selection), so the selection is drawn here too.
    override func drawBackground(in dirtyRect: NSRect) {
        guard let style else { return }
        if isSelected {
            let fill = style.selection
            fill.withAlphaComponent(fill.alphaComponent * (hovering ? 0.88 : 1)).setFill()  // raw: the Session row's hover lift
        } else if hovering {
            style.hover.setFill()
        } else {
            return
        }
        shape(style).fill()
    }

    private func shape(_ style: Style) -> NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: style.inset, dy: 0), xRadius: style.radius, yRadius: style.radius)
    }

    private func updateText() {
        let text = isSelected ? style?.onSelection : nil
        for case let cell as FileCell in subviews {
            if let style { cell.textSize = style.textSize }
            cell.selectedText = text
        }
    }
}
