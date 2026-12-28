import AppKit
import Files
import Git
import Layouts
import SwiftUI

/// The list of the Files and Changes tabs (ADR 0112, 0145, 0196): an `NSOutlineView`, so only visible rows exist and a
/// folder is read from disk when it opens (ADR 0203); or, for the Session's or git's changes, a flat list of changed files
/// with their counts (git's untracked files folded under one row, made when it opens). Clicking a file opens it;
/// clicking a folder opens or closes it. The selection is only what was chosen in it: selecting a tab doesn't move it
/// or scroll the list (ADR 0113).
struct FileOutline: NSViewRepresentable {
    let files: FilesModel
    /// Attach as Context on a file (ADR 0141); nil without a Session to attach to.
    var onAttach: ((String) -> Void)? = nil
    /// Open File on a changed file: the file as it is, in the Files tab.
    var onOpenFile: ((String) -> Void)? = nil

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
        outline.setAccessibilityLabel(files.kind == .changes ? "Changed files" : "Files")
        context.coordinator.outline = outline
        outline.onScroll = { [weak coordinator = context.coordinator] in coordinator?.keepScroll() }
        outline.onLayout = { [weak coordinator = context.coordinator] in coordinator?.restoreScroll() }

        let scroll = PanelScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = outline
        outline.watchScrolling()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // The code theme's tone may differ from the window's (ADR 0125).
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        context.coordinator.onAttach = onAttach
        context.coordinator.onOpenFile = onOpenFile
        context.coordinator.setStyle(FileRowView.Style(theme: context.environment.theme))
        context.coordinator.update()
    }

    /// A row: a folder or file of the tree. Kept small: with every folder open a large repo has one per path.
    class Node: NSObject {
        let entry: FileEntry
        /// The path of the folder it's in: one string for all of the folder's rows.
        let folder: String
        var children: [Node]?
        var path: String { entry.path(in: folder) }

        init(entry: FileEntry, folder: String) {
            self.entry = entry
            self.folder = folder
        }
    }

    /// A changed file in the Session or Git list.
    final class ChangeNode: Node {
        let row: FilesModel.ChangeRow

        init(_ row: FilesModel.ChangeRow) {
            self.row = row
            super.init(entry: FileEntry(name: row.path, isFolder: false), folder: "")
        }
    }

    /// Git's untracked files, folded under one row; their rows are made when it opens (there can be thousands).
    final class UntrackedNode: Node {
        let paths: [String]

        init(_ paths: [String]) {
            self.paths = paths
            super.init(entry: FileEntry(name: "", isFolder: true), folder: "")
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let files: FilesModel
        var onAttach: ((String) -> Void)?
        var onOpenFile: ((String) -> Void)?
        weak var outline: NSOutlineView?
        private var roots: [Node] = []
        /// What the rows were built from.
        private struct Shown: Equatable {
            var mode: FilesModel.Mode
            var folder: URL?
            var session: [FilesModel.ChangeRow] = []
            var git = FilesModel.GitState.idle
        }
        private var shown: Shown?
        /// Where to scroll the list shown, once its rows are there and laid out.
        private var toScroll: CGFloat?
        private var shownFolders = 0
        private var shownMarks = 0
        private var shownCounts = 0
        private var shownRefreshes = 0
        private var restoring = false
        /// The path last chosen in the list, selected again when the rows are rebuilt.
        private var chosen: String?
        private var style: FileRowView.Style?
        lazy var menu: NSMenu = {
            let menu = NSMenu()
            menu.delegate = self
            return menu
        }()

        init(files: FilesModel) { self.files = files }

        /// Rebuilds the rows when the listing or the changes shown change; keeps open folders open.
        func update() {
            guard let outline else { return }
            if shownMarks != files.gitStatus.generation {
                shownMarks = files.gitStatus.generation
                // New git marks: the rows on screen show them again; the others get theirs when they're made.
                refreshRows { !($0 is ChangeNode) && !($0 is UntrackedNode) }
            }
            if shownCounts != files.lineCounts.generation || shownRefreshes != files.gitRefreshes {
                // New counts show; after a git run the rows on screen are offered for counting again (only files
                // whose date changed are read).
                shownCounts = files.lineCounts.generation
                shownRefreshes = files.gitRefreshes
                refreshRows { ($0 as? ChangeNode)?.row.kind == .untracked }
            }
            var new = Shown(mode: files.mode, folder: files.folder)
            switch files.mode {
            case .files: break  // its folders update one by one
            case .session: new.session = files.sessionRows
            case .git: new.git = files.git
            }
            let foldersChanged = shownFolders != files.generation
            shownFolders = files.generation
            guard new != shown else {
                if foldersChanged, new.mode == .files { updateFolders() }
                return
            }
            // Each list keeps where it was scrolled to, also while the panel is closed.
            if shown?.mode != new.mode || shown?.folder != new.folder { toScroll = files.scrolled[new.mode] ?? 0 }
            shown = new
            switch new.mode {
            case .files:
                roots = (files.loadedChildren(of: "") ?? []).map { Node(entry: $0, folder: "") }
            case .session:
                roots = new.session.map(ChangeNode.init)
            case .git:
                if case .loaded(let tracked, let untracked) = new.git {
                    // The same untracked files keep their row and the rows made under it.
                    let kept = (roots.last as? UntrackedNode).flatMap { $0.paths == untracked ? $0 : nil }
                    roots = tracked.map(ChangeNode.init) + (untracked.isEmpty ? [] : [kept ?? UntrackedNode(untracked)])
                } else {
                    roots = []
                }
            }
            restoring = true
            outline.reloadData()
            if new.mode == .files { expandSaved(roots) }
            if let untracked = roots.last as? UntrackedNode, files.untrackedExpanded { outline.expandItem(untracked) }
            restoreChosen()
            restoring = false
            restoreScroll()
        }

        /// Scrolls a list just shown to where it was left. It waits for the rows (read off the main thread) and for the
        /// views to have their size.
        func restoreScroll() {
            guard let y = toScroll, let outline, let scroll = outline.enclosingScrollView, outline.numberOfRows > 0 else { return }
            let clip = scroll.contentView
            let height = outline.rect(ofRow: outline.numberOfRows - 1).maxY
            guard clip.bounds.height > 0, outline.frame.height >= height else { return }
            toScroll = nil
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(0, min(y, outline.frame.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
        }

        /// The list was scrolled: remembers where, unless it's still to be scrolled there or on its way out.
        func keepScroll() {
            guard toScroll == nil, let outline, outline.numberOfRows > 0, let shown, shown.folder != nil,
                  shown.folder == files.folder, shown.mode == files.mode,
                  let clip = outline.enclosingScrollView?.contentView, clip.bounds.height > 0 else { return }
            files.scrolled[shown.mode] = clip.bounds.origin.y
        }

        /// Updates the rows of the folders whose contents changed. The rows of what's still there stay the same objects,
        /// so the outline keeps them open and the list where it's scrolled to.
        private func updateFolders() {
            guard let outline else { return }
            restoring = true
            func update(_ nodes: [Node], _ folder: String, _ parent: Node?) {
                var nodes = nodes
                if let entries = files.loadedChildren(of: folder), entries != nodes.map(\.entry) {
                    let old = Dictionary(nodes.map { ($0.entry, $0) }, uniquingKeysWith: { a, _ in a })
                    nodes = entries.map { old[$0] ?? Node(entry: $0, folder: folder) }
                    if let parent { parent.children = nodes } else { roots = nodes }
                    outline.reloadItem(parent, reloadChildren: true)
                }
                for node in nodes { if let children = node.children { update(children, node.path, node) } }
            }
            update(roots, "", nil)
            expandSaved(roots)  // a folder that came back, or the first read
            restoreChosen()
            restoring = false
            restoreScroll()
        }

        /// Configures the rows on screen that `which` picks again.
        private func refreshRows(_ which: (Node) -> Bool) {
            outline?.enumerateAvailableRowViews { row, index in
                guard let cell = row.view(atColumn: 0) as? FileCell, let node = outline?.item(atRow: index) as? Node,
                      which(node) else { return }
                configure(cell, node)
            }
        }

        /// The rows' text size and selection and hover colors, from the theme; redraws the rows when they change.
        func setStyle(_ new: FileRowView.Style) {
            guard new != style else { return }
            let resized = style?.textSize != new.textSize
            style = new
            outline?.enumerateAvailableRowViews { row, _ in (row as? FileRowView)?.style = new }
            // A change row's height follows the text size.
            if resized, files.mode != .files, let outline, outline.numberOfRows > 0 {
                outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
            }
        }

        private func expandSaved(_ nodes: [Node]) {
            for node in nodes where node.entry.isFolder && files.expanded.contains(node.path) {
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
                  let node = outline.item(atRow: outline.selectedRow) as? Node, !(node is UntrackedNode) else { return }
            chosen = node.path
            if node is ChangeNode {
                if files.selected != .init(path: node.path, mode: files.mode) { files.openChange(node.path) }
            } else if !node.entry.isFolder, files.selected != .init(path: node.path) {
                files.open(node.path)
            }
        }

        /// The row showing `path`, if it's made and its folders are open.
        private func rowOf(_ path: String) -> Int? {
            guard let outline, let node = node(path) else { return nil }
            let row = outline.row(forItem: node)
            return row >= 0 ? row : nil
        }

        /// The node made for `path`: in a change list, among the rows (and the untracked ones if made); in the tree,
        /// down its folders from the top, only through children already made (no index by path, which would cost a
        /// table entry per row).
        private func node(_ path: String) -> Node? {
            if files.mode != .files {
                return roots.first { $0.path == path && $0 is ChangeNode }
                    ?? (roots.last as? UntrackedNode)?.children?.first { $0.path == path }
            }
            var level = roots
            var start = path.startIndex
            while true {
                let end = path[start...].firstIndex(of: "/") ?? path.endIndex
                let name = path[start..<end]
                guard let node = level.first(where: { $0.entry.name[...] == name }) else { return nil }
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
                if let untracked = node as? UntrackedNode {
                    node.children = untracked.paths.map { ChangeNode(.init(path: $0, kind: .untracked)) }
                } else {
                    let path = node.path
                    node.children = files.children(of: path).map { Node(entry: $0, folder: path) }
                }
            }
            return node.children ?? []
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item).count }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(item)[index] }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.entry.isFolder == true }

        // MARK: Delegate

        /// A changed file's row has its folder on a second line, so it's as tall as the two lines need.
        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            guard let change = item as? ChangeNode, !(change.row.path as NSString).deletingLastPathComponent.isEmpty
            else { return outlineView.rowHeight }
            return FileCell.twoLineHeight(textSize: style?.textSize ?? NSFont.systemFontSize)
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let id = NSUserInterfaceItemIdentifier("file")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? FileCell ?? FileCell(identifier: id)
            cell.textSize = style?.textSize ?? NSFont.systemFontSize
            if let style { cell.diffColors = (style.added, style.removed) }
            configure(cell, node)
            return cell
        }

        private func configure(_ cell: FileCell, _ node: Node) {
            if let change = node as? ChangeNode {
                var row = change.row
                if row.kind == .untracked {
                    if let counted = files.lineCounts.known[row.path] { row.added = counted }
                    files.lineCounts.count([row.path])
                }
                cell.configure(change: row)
            } else if let untracked = node as? UntrackedNode {
                cell.configure(untracked: untracked.paths.count)
            } else {
                let path = node.path
                cell.configure(node, mark: node.entry.isFolder ? files.gitStatus.folderMark(path) : files.gitStatus.mark(path),
                               ignored: files.gitStatus.isIgnored(path))
            }
        }

        /// Typing a name selects its row (the cells have no `textField` for the table to read it from).
        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
            guard let node = item as? Node else { return nil }
            if node is ChangeNode { return (node.path as NSString).lastPathComponent }
            return node is UntrackedNode ? "Unversioned Files" : node.entry.name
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
            if node is UntrackedNode { files.untrackedExpanded = true } else { files.expanded.insert(node.path) }
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !restoring, let node = notification.userInfo?["NSObject"] as? Node else { return }
            if node is UntrackedNode { files.untrackedExpanded = false } else { files.expanded.remove(node.path) }
        }

        @objc func clicked() {
            guard let outline, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
            if node.entry.isFolder {
                if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
            } else if node is ChangeNode {
                files.openChange(node.path)
            } else {
                files.open(node.path)
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline, outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node,
                  !(node is UntrackedNode) else { return }
            let path = node.path
            let deleted = (node as? ChangeNode)?.row.kind == .deleted
            func item(_ title: String, _ action: @escaping () -> Void) {
                menu.addItem(ClosureMenuItem(title: title, action: action))
            }
            if !deleted {
                if !node.entry.isFolder, let onAttach {
                    item("Attach as Context") { onAttach(path) }
                    menu.addItem(.separator())
                }
                // A change's row opens its diff; this opens the file as it is (ADR 0145).
                if node is ChangeNode {
                    if let onOpenFile { item("Open File") { onOpenFile(path) } }
                } else if !node.entry.isFolder {
                    item("Open") { [files] in files.open(path) }
                }
                item("Open in Default App") { [files] in files.openInDefaultApp(path) }
                item("Reveal in Finder") { [files] in files.revealInFinder(path) }
                menu.addItem(.separator())
            }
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

/// A list row: an icon, the name, and a dot for git changes (the tree) or the lines added and removed (a change
/// list, its full path as the tooltip).
final class FileCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    /// A changed file's folder, under its name.
    private let detail = NSTextField(labelWithString: "")
    private let dot = NSView()
    private let counts = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        icon.imageScaling = .scaleNone  // the icons are drawn at their own 16 pt
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        // One line each: an attributed string's own line break mode would otherwise wrap it past the row.
        for text in [label, detail] {
            text.maximumNumberOfLines = 1
            text.usesSingleLineMode = true
        }
        detail.lineBreakMode = .byTruncatingMiddle
        detail.isHidden = true
        let lines = NSStackView(views: [label, detail])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 0
        lines.detachesHiddenViews = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3  // raw: a 6 pt dot (visual-design.md, Files panel)
        counts.alignment = .right
        for view in [icon, lines, dot, counts] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Not the cell's `imageView`: the source list would size it by row depth (top-level icons larger). Nor its
        // `textField`: the table sets that one's text again in its own font and color, dropping the name's attributes
        // (a deleted file's strikethrough); typing a name selects its row through the delegate instead.
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),  // beside the name, not between the lines
            icon.widthAnchor.constraint(equalToConstant: 20),  // raw: the icon column, a 16 pt icon and its margin
            lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),  // raw: icon-to-name gap
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.leadingAnchor.constraint(greaterThanOrEqualTo: lines.trailingAnchor, constant: 6),  // raw: name-to-dot gap
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),  // raw: the row's trailing inset
            dot.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),  // raw: the dot
            dot.heightAnchor.constraint(equalToConstant: 6),  // raw: the dot
            counts.leadingAnchor.constraint(greaterThanOrEqualTo: lines.trailingAnchor, constant: 8),  // raw: name-to-counts gap
            counts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),  // raw: the row's trailing inset
            counts.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lines.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        counts.setContentCompressionResistancePriority(.required, for: .horizontal)
        counts.setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    /// A changed file's row with its folder under the name: both lines and the one-line row's margin around them.
    static func twoLineHeight(textSize: CGFloat) -> CGFloat {
        let measure = NSLayoutManager()
        let lines = measure.defaultLineHeight(for: .ui(size: textSize)) + measure.defaultLineHeight(for: .ui(size: textSize - 2))  // raw: the folder line, a step smaller
        return max(24, ceil(lines) + 8)  // raw: a one-line row's height, and 4 pt above and below the lines
    }

    private enum Shown {
        case entry(FileEntry, ignored: Bool)
        case change(FilesModel.ChangeRow)
        case untracked(Int)
    }
    private var shown: Shown?
    /// The row's text color and weight while it's selected (`FileRowView` sets it), like the Session list's.
    var selectedText: NSColor? {
        didSet { if selectedText != oldValue { showText() } }
    }
    /// The theme's `type.ui`, like the open files' tabs.
    var textSize = NSFont.systemFontSize {
        didSet { if textSize != oldValue { showText() } }
    }
    /// The theme's diff colors, for the counts.
    var diffColors: (added: NSColor, removed: NSColor) = (.systemGreen, .systemRed)

    func configure(_ node: FileOutline.Node, mark: FileMark?, ignored: Bool) {
        let entry = node.entry
        shown = .entry(entry, ignored: ignored)
        icon.alphaValue = ignored ? 0.5 : 1  // raw: dimmed with the name
        icon.image = entry.isFolder ? FileIcons.folder() : FileIcons.image(for: entry.name)
        toolTip = entry.name  // the whole name when the column cuts it
        dot.isHidden = mark == nil
        dot.layer?.backgroundColor = (mark == .added ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        showText()
        setAccessibilityLabel(entry.name + (mark == .added ? ", new" : mark == .modified ? ", modified" : "") + (ignored ? ", ignored by git" : ""))
    }

    func configure(change row: FilesModel.ChangeRow) {
        shown = .change(row)
        icon.alphaValue = 1
        let name = (row.path as NSString).lastPathComponent
        icon.image = FileIcons.image(for: name)
        toolTip = row.path
        dot.isHidden = true
        showText()
        let state = switch row.kind {
        case .modified: ""
        case .added: ", new"
        case .untracked: ", untracked"
        case .deleted: ", deleted"
        }
        let lines = [row.added.map { "\($0) added" }, row.removed.map { "\($0) removed" }].compactMap { $0 }
        setAccessibilityLabel(name + state + (lines.isEmpty ? "" : ", " + lines.joined(separator: ", ")))
    }

    func configure(untracked count: Int) {
        shown = .untracked(count)
        icon.alphaValue = 1
        icon.image = FileIcons.folder()
        toolTip = "Files git doesn't track yet (not ignored)"
        dot.isHidden = true
        showText()
        setAccessibilityLabel("Unversioned Files, \(count) file\(count == 1 ? "" : "s")")
    }

    /// An attributed string's paragraph style wins over the field's line break mode: without this, a long name is cut
    /// with no "…". In the middle, so the extension stays.
    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()

    private func showText() {
        let font = NSFont.ui(size: textSize, weight: selectedText == nil ? .regular : .medium)
        let color = selectedText ?? .labelColor
        let small = NSFont.uiMono(size: textSize - 2)  // raw: the counts a step smaller, as in the header
        switch shown {
        case .entry(let entry, let ignored)?:
            let color = selectedText ?? (ignored ? .tertiaryLabelColor : .labelColor)
            detail.isHidden = true
            label.lineBreakMode = .byTruncatingMiddle
            label.attributedStringValue = NSAttributedString(string: entry.name, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: Self.truncating])
            counts.stringValue = ""
        case .change(let row)?:
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: Self.truncating]
            if row.kind == .deleted {
                attributes[.foregroundColor] = selectedText ?? .secondaryLabelColor
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            // The name, then under it its folder dimmed and a step smaller (files of the same name tell apart).
            let path = row.path as NSString
            label.lineBreakMode = .byTruncatingMiddle
            label.attributedStringValue = NSAttributedString(string: path.lastPathComponent, attributes: attributes)
            let folder = path.deletingLastPathComponent
            detail.isHidden = folder.isEmpty
            detail.attributedStringValue = NSAttributedString(string: (folder as NSString).abbreviatingWithTildeInPath, attributes: [
                .font: NSFont.ui(size: textSize - 2),  // raw: the folder a step smaller
                .foregroundColor: selectedText?.withAlphaComponent(0.6) ?? NSColor.tertiaryLabelColor,  // raw: dimmed on the selection
            ])
            let text = NSMutableAttributedString()
            if let added = row.added, row.kind != .deleted || added > 0 {
                text.append(NSAttributedString(string: "+\(added)", attributes: [.font: small, .foregroundColor: selectedText ?? diffColors.added]))
            }
            if let removed = row.removed, row.kind != .untracked, row.kind != .added || removed > 0 {
                if text.length > 0 { text.append(NSAttributedString(string: " ", attributes: [.font: small])) }
                text.append(NSAttributedString(string: "−\(removed)", attributes: [.font: small, .foregroundColor: selectedText ?? diffColors.removed]))
            }
            counts.attributedStringValue = text
        case .untracked(let count)?:
            detail.isHidden = true
            label.lineBreakMode = .byTruncatingTail
            label.attributedStringValue = NSAttributedString(string: "Unversioned Files", attributes: [.font: font, .foregroundColor: color])
            counts.attributedStringValue = NSAttributedString(string: count.formatted(), attributes: [
                .font: small, .foregroundColor: selectedText ?? .secondaryLabelColor,
            ])
        case nil:
            break
        }
    }
}

/// The tree's outline view. It tracks which row is under the pointer itself, so the hover moves when the rows
/// scroll or change under a still pointer (a row's own tracking area only hears the pointer move).
final class FileOutlineView: NSOutlineView {
    private var hoverArea: NSTrackingArea?
    var onScroll: (() -> Void)?
    var onLayout: (() -> Void)?

    /// Updates the hover when the clip view scrolls.
    func watchScrolling() {
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification,
                                               object: clip)
    }

    @objc private func clipScrolled() {
        updateHover()
        onScroll?()
    }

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
        onLayout?()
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
        var added: NSColor
        var removed: NSColor

        @MainActor init(theme: Theme) {
            selection = NSColor(hex: theme.palette.selection)
            onSelection = NSColor(hex: theme.palette.onSelection)
            hover = CodeTextView.textColor(theme).withAlphaComponent(0.07)  // raw: the Session row's hover wash
            radius = theme.radius.bubble
            inset = theme.spacing.s
            textSize = theme.type.ui
            added = NSColor(hex: theme.palette.added)
            removed = NSColor(hex: theme.palette.removed)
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
            if let style {
                cell.textSize = style.textSize
                cell.diffColors = (style.added, style.removed)
            }
            cell.selectedText = text
        }
    }
}
