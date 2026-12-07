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

    func makeCoordinator() -> Coordinator { Coordinator(files: files) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.headerView = nil
        outline.style = .sourceList
        outline.backgroundColor = .clear  // on the panel's own surface, not the source list's
        outline.rowSizeStyle = .default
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
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // The code theme's tone may differ from the window's (ADR 0126).
        let appearance = context.environment.theme.nsAppearance
        if scroll.appearance?.name != appearance?.name { scroll.appearance = appearance }
        context.coordinator.update()
    }

    /// A row: a folder or file of the tree, or a filter match.
    final class Node: NSObject {
        let entry: FileTree.Entry
        let match: FuzzyMatch.Result?
        var children: [Node]?

        init(entry: FileTree.Entry, match: FuzzyMatch.Result? = nil) {
            self.entry = entry
            self.match = match
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let files: FilesModel
        weak var outline: NSOutlineView?
        private var roots: [Node] = []
        /// Every node made so far, by path: finds the chosen row again without walking the rows.
        private var nodes: [String: Node] = [:]
        private var shown: (generation: Int, results: [FuzzyMatch.Result], folder: URL?) = (-1, [], nil)
        private var restoring = false
        /// The path last chosen in the tree, selected again when the rows are rebuilt.
        private var chosen: String?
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
            if shown.generation == files.generation, shown.folder == files.folder, shown.results == files.results { return }
            shown = (files.generation, files.results, files.folder)
            nodes = [:]
            if filtering {
                roots = files.results.map { r in
                    Node(entry: FileTree.Entry(name: (r.path as NSString).lastPathComponent, path: r.path, isFolder: false), match: r)
                }
            } else {
                roots = (files.tree?.children(of: "") ?? []).map { Node(entry: $0) }
            }
            remember(roots)
            restoring = true
            outline.reloadData()
            if !filtering { expandSaved(roots) }
            restoreChosen()
            restoring = false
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
            guard let outline, let node = nodes[path] else { return nil }
            let row = outline.row(forItem: node)
            return row >= 0 ? row : nil
        }

        private func remember(_ made: [Node]) {
            for node in made { nodes[node.entry.path] = node }
        }

        // MARK: Data source

        private func children(_ item: Any?) -> [Node] {
            guard let node = item as? Node else { return roots }
            if node.children == nil {
                node.children = (files.tree?.children(of: node.entry.path) ?? []).map { Node(entry: $0) }
                remember(node.children ?? [])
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
            cell.configure(node, mark: node.entry.isFolder ? files.folderMark(node.entry.path) : files.mark(node.entry.path))
            return cell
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
        icon.symbolConfiguration = .init(scale: .small)
        icon.contentTintColor = .secondaryLabelColor
        // Only a wider symbol than the column shrinks (the folder, 19 pt, keeps its size).
        icon.imageScaling = .scaleProportionallyDown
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
            // Symbols sit on the text's baseline, so centred they ride high; 2 pt down puts the glyph's middle on
            // the disclosure chevron's (measured on the rendered rows).
            icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),  // raw: the measured offset
            icon.widthAnchor.constraint(equalToConstant: 20),  // raw: the icon column, as wide as the widest symbol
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

    func configure(_ node: FileOutline.Node, mark: FileMark?) {
        let entry = node.entry
        icon.image = NSImage(systemSymbolName: entry.isFolder ? "folder" : FileIcons.symbol(for: entry.name),
                             accessibilityDescription: nil)
        if let match = node.match {
            // The whole name first; only the folder after it gets cut.
            label.lineBreakMode = .byTruncatingTail
            label.attributedStringValue = Self.matchText(match)
        } else {
            label.lineBreakMode = .byTruncatingMiddle
            label.stringValue = entry.name
        }
        dot.isHidden = mark == nil
        dot.layer?.backgroundColor = (mark == .added ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        setAccessibilityLabel(entry.name + (mark == .added ? ", new" : mark == .modified ? ", modified" : ""))
    }

    /// "name  folder/" with the matched letters in bold.
    private static func matchText(_ match: FuzzyMatch.Result) -> NSAttributedString {
        let path = match.path as NSString
        let nameStart = path.length - path.lastPathComponent.utf16.count
        let size = NSFont.systemFontSize
        let out = NSMutableAttributedString(string: path.lastPathComponent, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor,
        ])
        for at in match.matched where at >= nameStart {
            out.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: size), range: NSRange(location: at - nameStart, length: 1))
        }
        if nameStart > 0 {
            out.append(NSAttributedString(string: "  " + path.substring(to: nameStart - 1), attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor,
            ]))
        }
        return out
    }
}

/// SF Symbols for files by extension, calm and generic.
enum FileIcons {
    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "md", "markdown", "txt", "rst": "doc.text"
        case "json", "yaml", "yml", "toml", "plist", "ini", "xml", "lock": "doc.badge.gearshape"
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "ico", "icns": "photo"
        case "html", "htm": "globe"
        case "css", "scss", "sass", "less": "paintbrush"
        case "sh", "bash", "zsh", "fish": "terminal"
        case "": "doc"
        default: "chevron.left.forwardslash.chevron.right"
        }
    }
}
