import Files
import Layouts
import SwiftUI

/// The side pane's Files tab (ADRs 0112, 0113, 0194): the open files across the top, then the shown file's path over a
/// read-only code viewer and, trailing, the Session folder's tree, which can be hidden.
struct FilesPanel: View {
    let folder: URL
    @Environment(AppModel.self) private var model
    @AppStorage("filesTreeWidth") private var treeWidth: Double = 260
    @AppStorage("filesTreeShown") private var treeShown = true

    var body: some View {
        let files = model.files
        FilesSplit(files: files, listWidth: $treeWidth, listShown: treeShown) {
            Button { model.findInFiles() } label: { Label("Find in Files", systemImage: "text.magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help("Search the files' text (⌘⇧F)")
            ListToggle(shown: $treeShown, name: "File Tree")
        } pathRow: { path in
            HStack(spacing: 0) {
                PathBar(files: files, path: path)
                Spacer(minLength: 0)
                FileActionsMenu(files: files, path: path)
            }
        }
        .task(id: folder) { files.attach(folder) }
        .onDisappear { files.detach() }
    }
}

/// What the Files and Changes tabs share: the open files and the tab's buttons in a row, then the shown file under its
/// path, and the list trailing.
struct FilesSplit<Buttons: View, PathRow: View>: View {
    let files: FilesModel
    @Binding var listWidth: Double
    let listShown: Bool
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let pathRow: (String) -> PathRow
    @Environment(\.theme) private var theme
    @Environment(ToggleState.self) private var toggles

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.spacing.xs) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(files.tabs) { tab in
                            FileViewerTab(path: tab.path, mode: tab.mode,
                                          twice: files.tabs.contains { $0.path == tab.path && $0.id != tab.id },
                                          selected: tab.id == files.selected,
                                          select: { files.select(tab.id) }, close: { files.close(tab.id) })
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .fixedSize(horizontal: files.tabs.isEmpty, vertical: false)
                .modifier(FollowsSidebar())
                Spacer(minLength: 0)
                buttons
            }
            .padding(.horizontal, theme.spacing.s)
            .panelBarControls(theme)
            Hairline().padding(.leading, -toggles.sidePane.uncovers(toggles.sidebarSlides))
            TreeSplit(treeWidth: listWidth) {
                VStack(spacing: 0) {
                    if let path = files.selected?.path {
                        pathRow(path)
                            .environment(\.chromeCircle, theme.controls.send)
                            .padding(.horizontal, theme.spacing.m)
                            .frame(height: theme.controls.send + theme.spacing.s)
                    }
                    FileViewerPane(files: files, listShown: listShown).frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity)
                .modifier(FollowsSidebar())
                if listShown {
                    Hairline(axis: .vertical)
                        .overlay { PanelResizeHandle(width: $listWidth, range: 180...480) }
                    FileTreePane(files: files)
                        // While the pane's content moves, the viewer goes under the list.
                        .background(theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor))
                }
            }
            // Fills the panel even with no file open and the list hidden, so the header stays on top.
            .frame(maxHeight: .infinity)
        }
    }
}

/// Shows or hides the list beside the viewer.
struct ListToggle: View {
    @Binding var shown: Bool
    let name: String

    var body: some View {
        let title = (shown ? "Hide " : "Show ") + name
        Button { shown.toggle() } label: { Label(title, systemImage: "list.bullet.indent") }
            .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
            .help((shown ? "Hide the " : "Show the ") + name.lowercased())
    }
}

/// The shown file's ⋯ menu; `extra` goes first.
struct FileActionsMenu<Extra: View>: View {
    let files: FilesModel
    let path: String
    @ViewBuilder let extra: Extra

    var body: some View {
        Menu {
            extra
            Button("Open in Default App") { files.openInDefaultApp(path) }
            Button("Reveal in Finder") { files.revealInFinder(path) }
            Divider()
            Button("Copy Path") { files.copyPath(path, relative: false) }
            Button("Copy Relative Path") { files.copyPath(path, relative: true) }
        } label: {
            Label("File actions", systemImage: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.chromeGhost)
        .fixedSize()
        .help("Open, reveal or copy the path")
    }
}

extension FileActionsMenu where Extra == EmptyView {
    init(files: FilesModel, path: String) { self.init(files: files, path: path) { EmptyView() } }
}

/// The viewer and, trailing, a line and the tree at its remembered width, at most half the panel. A `Layout`, so the
/// panel's width is read while laying out and never kept as state, which would redraw the panel on every frame of a
/// resize.
private struct TreeSplit: Layout {
    let treeWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: treeWidth * 2, height: treeWidth))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var end = bounds.maxX
        if subviews.count == 3 {
            let line = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height)).width
            for (subview, width) in [(subviews[2], min(treeWidth, bounds.width / 2)), (subviews[1], line)] {
                end -= width
                subview.place(at: CGPoint(x: end, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            }
        }
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: max(0, end - bounds.minX), height: bounds.height))
    }

    // None, as `PanelRow`: asked for one, a `Layout` lays its children out to find it.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }
}

/// The shown file's contents (or why they aren't shown), with the Session's code comments under their lines and
/// + in the gutter to add one (ADR 0114).
struct FileViewerPane: View {
    let files: FilesModel
    let listShown: Bool
    @Environment(AppModel.self) private var model
    /// The lines a new comment is being written on, in which file.
    @State private var draft: (path: String, lines: ClosedRange<Int>)?
    /// The comment being edited.
    @State private var editing: CodeComment.ID?

    var body: some View {
        if let file = files.selectedFile {
            content(file).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("No file open", systemImage: files.kind == .changes ? "plusminus" : "doc.text",
                                   description: Text(listShown ? "Choose a file in the list." : "Show the list to choose a file."))
        }
    }

    @ViewBuilder private func content(_ file: FilesModel.OpenFile) -> some View {
        switch file.content {
        // One code view while a tab's text is read again: switching tabs must not rebuild it (each rebuilt
        // NSTextView kept ~2 MB).
        case nil, .text?:
            // A diff tab shows nothing until its diff is known: folded, it would show the whole file first.
            let waits = files.waitsForDiff(file)
            let text = { if !waits, case .text(let text)? = file.content { text } else { "" } }()
            CodeTextView(id: (file.isDiff ? "\(file.mode):" : "") + file.path, version: waits ? -1 : file.version, text: text,
                         spans: file.content == nil ? nil : file.spans,
                         cards: cards(file.path, text: text),
                         reveal: files.reveal.flatMap { $0.tab == file.id ? ($0.line, $0.token) : nil },
                         onAddComment: model.selectedSessionID == nil ? nil : { lines in
                             editing = nil
                             draft = (file.path, lines)
                         },
                         onAttach: model.selectedSessionID == nil ? nil : { lines, selected in
                             model.attachExcerpt(path: file.path, lines: lines, text: selected)
                         },
                         diff: files.diff(for: file),
                         onVisibleLines: { [files] lines in files.visibleLines = (file.path, lines) },
                         path: file.path,
                         folds: files.folds(for: file, keep: commentLines(file.path)),
                         onExpand: { [files] lines in files.expand(file.id, lines) })
        case .binary?:
            note("Binary file", "doc", "This file isn't text.", file.path)
        case .tooLarge(let bytes)?:
            note("Too large to show", "doc", ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                 + " (up to " + ByteCountFormatter.string(fromByteCount: Int64(FileContent.limit), countStyle: .file) + " is shown).",
                 file.path)
        case .unreadable(let message)?:
            if let row = files.changeRow(file.path, in: file.mode), row.kind == .deleted {
                note("Deleted", "trash", row.removed.map { "This file was deleted: \($0) line\($0 == 1 ? "" : "s") removed." }
                     ?? "This file was deleted.", nil)
            } else {
                note("Can't read this file", "exclamationmark.triangle", message, file.path)
            }
        }
    }

    /// The lines (0-based) of the file's comments and of the one being written: they show while unchanged lines fold.
    private func commentLines(_ path: String) -> IndexSet {
        var lines = IndexSet()
        for comment in model.pendingComments where comment.path == path {
            lines.insert(integersIn: (comment.line - 1)..<max(comment.line, comment.lastLine))
        }
        if let draft, draft.path == path { lines.insert(integersIn: (draft.lines.lowerBound - 1)..<draft.lines.upperBound) }
        return lines
    }

    /// The cards under the shown file's lines: its comments (one of them maybe being edited) and a new one.
    private func cards(_ path: String, text: String) -> [LineCard] {
        var cards: [LineCard] = model.pendingComments.filter { $0.path == path }.map { comment in
            if comment.id == editing {
                return LineCard(id: "edit-" + comment.id.uuidString, line: comment.lastLine, view: AnyView(
                    CommentEditorCard(label: CommentLines.label(comment.line, comment.lastLine), text: comment.text, save: { text in
                        model.editComment(comment.id, text: text)
                        editing = nil
                    }, cancel: { editing = nil })))
            }
            return LineCard(id: comment.id.uuidString, line: comment.lastLine, view: AnyView(
                CommentCard(comment: comment, edit: {
                    draft = nil
                    editing = comment.id
                }, remove: { model.removeComment(comment.id) })))
        }
        if let draft, draft.path == path {
            let lines = draft.lines
            cards.append(LineCard(id: "draft-\(lines)", line: lines.upperBound, view: AnyView(
                CommentEditorCard(label: CommentLines.label(lines.lowerBound, lines.upperBound), save: { comment in
                    model.addComment(path: path, lines: lines, code: CodeCommentText.lines(lines, of: text) ?? "", text: comment)
                    self.draft = nil
                }, cancel: { self.draft = nil }))))
        }
        return cards
    }

    private func note(_ title: String, _ symbol: String, _ detail: String, _ path: String?) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            if let path { Button("Open in Default App") { files.openInDefaultApp(path) }.buttonStyle(.wash) }
        }
    }
}

/// An open file's tab: its file-type icon and name (the tree's icon, font and size), the selected one washed. A file open
/// from both lists of Changes says which one each tab is from.
private struct FileViewerTab: View {
    let path: String
    let mode: FilesModel.Mode
    /// The file has another tab.
    let twice: Bool
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    private var name: String { (path as NSString).lastPathComponent }

    /// The list it's from, and what its diff compares the file with.
    private var diff: (list: String, against: String)? {
        switch mode {
        case .files: nil
        case .session: ("Session", "the Session's changes")
        case .git: ("Git", "changes since the last commit")
        }
    }

    var body: some View {
        ClosableTab(name: name, selected: selected, select: select, close: close) {
            Image(nsImage: FileIcons.image(for: name, dark: colorScheme == .dark))
            Text(name).font(.ui(size: theme.type.ui))  // the tree's size and font
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
                .lineLimit(1)
            if twice, let diff {
                Text(diff.list).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textTertiary)
            }
        }
        .help(diff.map { "\(path) — \($0.against)" } ?? path)
        .accessibilityLabel(diff.map { "\(name), \($0.against)" } ?? name)
    }
}

/// The list beside the viewer: the folder's tree; in Changes (ADR 0196) the Session's changed files or git's, under the
/// switch between them (or why it's empty).
struct FileTreePane: View {
    @Bindable var files: FilesModel
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if files.kind == .changes {
                Picker("Show", selection: $files.mode) {
                    Text("Session").tag(FilesModel.Mode.session)
                    Text("Git").tag(FilesModel.Mode.git)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show the files this Session changed, or what changed since the last commit")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, theme.spacing.m)
                .frame(height: theme.controls.send + theme.spacing.m)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if files.mode == .files, files.listing?.truncated == true {
                Text("Showing the first \(FileListing.walkLimit.formatted()) files")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
                    .padding(theme.spacing.s)
            }
        }
    }

    /// One outline for both lists of changes (it keeps each list's scroll position), unless the list is loading or empty.
    @ViewBuilder private var content: some View {
        if let placeholder {
            if let (title, detail) = placeholder { note(title, detail) } else { ProgressView() }
        } else {
            FileOutline(files: files, onAttach: model.selectedSessionID == nil ? nil : { model.attachFile($0) },
                        onOpenFile: { model.showFile($0) })
        }
    }

    /// What shows instead of the list: nil for the list, `.some(nil)` while it loads, else why it's empty.
    private var placeholder: (title: String, detail: String)?? {
        switch files.mode {
        case .files:
            return files.tree == nil && files.loading ? .some(nil) : nil
        case .session:
            if model.changes == nil { return .some(nil) }
            return files.sessionRows.isEmpty ? ("No changes", "This Session hasn't edited or written any files.") : nil
        case .git:
            switch files.git {
            case .idle, .loading: return .some(nil)
            case .notRepository: return ("Not a git repository", "This folder isn't in a git repository.")
            case .failed(let message): return ("Can't read git's changes", message)
            case .loaded(let tracked, let untracked):
                return tracked.isEmpty && untracked.isEmpty ? ("No changes", "Nothing changed since the last commit.") : nil
            }
        }
    }

    private func note(_ title: String, _ detail: String) -> some View {
        VStack(spacing: theme.spacing.xs) {
            Text(title).font(.ui(size: theme.type.ui, weight: .medium))
            Text(detail).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(theme.spacing.l)
    }
}

/// `+N −M` in the diff colors.
struct DiffCounts: View {
    @Environment(\.theme) private var theme
    let added: Int
    let removed: Int
    /// Leaves out a side that is zero ("−2" rather than "+0 −2"), as the transcript's change card does.
    var hidesZero = false

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            if !(hidesZero && added == 0) { Text("+\(added)").foregroundStyle(theme.palette.color(\.added)) }
            if !(hidesZero && removed == 0) || (added == 0 && removed == 0) {
                Text("−\(removed)").foregroundStyle(theme.palette.color(\.removed))
            }
        }
        .monospacedDigit()
        .accessibilityElement()
        .accessibilityLabel("\(added) lines added, \(removed) removed")
    }
}
