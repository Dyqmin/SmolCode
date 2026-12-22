import Files
import Layouts
import SwiftUI

/// The Files panel (component `filesPanel`, ADR 0112, 0113): a header across the panel (the open files' tabs, what
/// the list shows), then the shown file's path over a read-only code viewer and, trailing, the Session folder's tree with a
/// filter, which can be hidden. No width while closed; both edges resize.
struct FilesPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let folder = model.selectedSessionFolder {
            SidePanel(.filesPanel, title: "Files", defaultWidth: 640, range: 480...1400) {
                FilesPanelContent(folder: folder)
            }
            .codeThemed()
        }
    }
}

private struct FilesPanelContent: View {
    let folder: URL
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage("filesTreeWidth") private var treeWidth: Double = 260
    @AppStorage("filesTreeShown") private var treeShown = true

    var body: some View {
        VStack(spacing: 0) {
            FilesHeader(files: model.files, treeShown: $treeShown, find: model.findInFiles) { model.filesPanelOpen = false }
            Hairline()
            TreeSplit(treeWidth: treeWidth) {
                VStack(spacing: 0) {
                    if let path = model.files.selected?.path {
                        HStack(spacing: 0) {
                            PathBar(files: model.files, path: path)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                    }
                    FileViewerPane(files: model.files, treeShown: treeShown).frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity)
                if treeShown {
                    Hairline(axis: .vertical)
                        .overlay { PanelResizeHandle(width: $treeWidth, range: 180...480) }
                    FileTreePane(files: model.files)
                }
            }
            // Fills the panel even with no file open and the tree hidden, so the header stays on top.
            .frame(maxHeight: .infinity)
        }
        .task(id: folder) { model.files.attach(folder) }
        .onChange(of: model.changesVersion, initial: true) { model.files.setSessionChanges(model.changes) }
        // The Session list (or a diff tab of it) follows the transcript while it shows: read again a moment after
        // it stops growing.
        .task(id: showsSessionChanges ? model.transcript?.generation : nil) {
            guard showsSessionChanges else { return }
            if model.changes != nil { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await model.loadChanges()
        }
        .onDisappear { model.files.detach() }
    }

    private var showsSessionChanges: Bool { model.files.mode == .session || model.files.selected?.mode == .session }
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

/// The top of the panel: its bar (the tabs, Find in Files, the tree's toggle, close), level with the other panels'
/// bars; then what the list shows (files, the Session's changes, git's) and the shown file's actions.
struct FilesHeader: View {
    @Bindable var files: FilesModel
    @Binding var treeShown: Bool
    /// Opens Find in Files (ADR 0118).
    let find: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            PanelBar(leading: theme.spacing.s, trailing: theme.spacing.s) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(files.tabs) { tab in
                            FileViewerTab(path: tab.path, mode: tab.mode, selected: tab.id == files.selected,
                                          select: { files.select(tab.id) }, close: { files.close(tab.id) })
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .fixedSize(horizontal: files.tabs.isEmpty, vertical: false)
                Spacer(minLength: 0)
                Button(action: find) { Label("Find in Files", systemImage: "text.magnifyingglass") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .help("Search the files' text (⌘⇧F)")
                Button { treeShown.toggle() } label: {
                    Label(treeShown ? "Hide File Tree" : "Show File Tree", systemImage: "sidebar.right")
                }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .help(treeShown ? "Hide the file tree" : "Show the file tree")
                Button(action: close) { Label("Close Files", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .help("Close the Files panel (⌘⇧E)")
            }
            HStack(spacing: theme.spacing.s) {
                Picker("Show", selection: mode) {
                    Text("Files").tag(FilesModel.Mode.files)
                    Text("Session").tag(FilesModel.Mode.session)
                    Text("Git").tag(FilesModel.Mode.git)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show the folder's files, the files this Session changed, or what changed since the last commit")
                Spacer(minLength: 0)
                if let path = files.selected?.path {
                    if let file = files.selectedFile, file.isDiff {
                        DiffNavigation(files: files, diff: files.diff(for: file))
                    }
                    actions(path)
                }
            }
            .padding(.horizontal, theme.spacing.m)
            .frame(height: theme.controls.send + theme.spacing.m)
        }
    }

    /// Choosing a list shows it, also when the tree was hidden.
    private var mode: Binding<FilesModel.Mode> {
        Binding(get: { files.mode }, set: { files.mode = $0; treeShown = true })
    }

    private func actions(_ path: String) -> some View {
        Menu {
            Button("Open in Default App") { files.openInDefaultApp(path) }
            Button("Reveal in Finder") { files.revealInFinder(path) }
            Divider()
            Button("Copy Path") { files.copyPath(path, relative: false) }
            Button("Copy Relative Path") { files.copyPath(path, relative: true) }
        } label: {
            Label("File actions", systemImage: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.chromeGhost)
        .environment(\.chromeCircle, theme.controls.send)
        .fixedSize()
        .help("Open, reveal or copy the path")
    }
}

/// The shown file's contents (or why they aren't shown), with the Session's code comments under their lines and
/// + in the gutter to add one (ADR 0114).
struct FileViewerPane: View {
    let files: FilesModel
    let treeShown: Bool
    @Environment(AppModel.self) private var model
    /// The lines a new comment is being written on, in which file.
    @State private var draft: (path: String, lines: ClosedRange<Int>)?
    /// The comment being edited.
    @State private var editing: CodeComment.ID?

    var body: some View {
        if let file = files.selectedFile {
            content(file).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("No file open", systemImage: "doc.text",
                                   description: Text(treeShown ? "Choose a file in the list." : "Show the file list to choose a file."))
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

/// An open file's tab: its file-type icon and name (the tree's icon, font and size), the selected one washed. Hovering shows × over the name's end,
/// the name fading out under it; the tab keeps its width, with no room set aside for ×. A diff tab (ADR 0145) has its
/// name in the accent color and ± after it.
private struct FileViewerTab: View {
    let path: String
    let mode: FilesModel.Mode
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var hoveringClose = false

    private var name: String { (path as NSString).lastPathComponent }

    /// What a diff tab compares the file with.
    private var against: String? {
        switch mode {
        case .files: nil
        case .session: "the Session's changes"
        case .git: "changes since the last commit"
        }
    }

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Image(nsImage: FileIcons.image(for: name, dark: colorScheme == .dark))
            Text(name).font(.ui(size: theme.type.ui))  // the tree's size and font
                .foregroundStyle(against != nil ? AnyShapeStyle(theme.palette.accentColor.opacity(selected ? 1 : 0.8))
                                 : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
                .lineLimit(1)
            if against != nil {
                Image(systemName: "plusminus").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                    .foregroundStyle(theme.palette.accentColor.opacity(selected ? 1 : 0.8))
            }
        }
            .padding(.horizontal, theme.spacing.m)
            .frame(height: theme.controls.send)
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    if hovering {
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: theme.spacing.m)
                        Color.clear.frame(width: theme.controls.icon - theme.spacing.xxs)
                    }
                }
            }
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? Wash.on : hovering ? Wash.hover : 0)))
            .overlay(alignment: .trailing) {
                if hovering {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                            .frame(width: theme.controls.icon - theme.spacing.xs, height: theme.controls.icon - theme.spacing.xs)
                            .background(Circle().fill(Color.primary.opacity(hoveringClose ? 0.12 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain).foregroundStyle(hoveringClose ? .textPrimary : .textSecondary)
                    .onHover { hoveringClose = $0 }
                    .padding(.trailing, theme.spacing.xs)
                    .help("Close \(name)")
                }
            }
            .contentShape(Capsule(style: .continuous))
            .onTapGesture(perform: select)
            .onHover { hovering = $0 }
            .help(against.map { "\(path) — \($0)" } ?? path)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(against.map { "\(name), \($0)" } ?? name)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
            .accessibilityAction(named: "Close", close)
    }
}

/// The list beside the viewer (ADR 0145): the folder's tree, the Session's changed files or git's (or why it's empty).
struct FileTreePane: View {
    let files: FilesModel
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if files.mode == .files, files.listing?.truncated == true {
                Text("Showing the first \(FileListing.walkLimit.formatted()) files")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
                    .padding(theme.spacing.s)
            }
        }
    }

    /// One outline for the three lists (it keeps each list's scroll position), unless the list is loading or empty.
    @ViewBuilder private var content: some View {
        if let placeholder {
            if let (title, detail) = placeholder { note(title, detail) } else { ProgressView() }
        } else {
            FileOutline(files: files, onAttach: model.selectedSessionID == nil ? nil : { model.attachFile($0) })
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

/// A diff tab's controls in the header (ADR 0145): its counts (or that nothing changed), a note when some of
/// the Session's edits aren't in the file any more, the previous and next change, the whole file or just the changes,
/// and the file as it is in a tab of its own.
private struct DiffNavigation: View {
    let files: FilesModel
    /// Nil until it's worked out.
    let diff: LineChanges?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            if let diff {
                Group {
                    if diff.isEmpty {
                        Text("No changes").foregroundStyle(.textSecondary)
                    } else {
                        DiffCounts(added: diff.addedCount, removed: diff.removedCount)
                    }
                }
                .font(.uiMono(size: theme.type.uiCaption))
                .padding(.trailing, theme.spacing.xs)
                if diff.unplaced > 0 {
                    Image(systemName: "info.circle").foregroundStyle(.textSecondary)
                        .help("\(diff.unplaced) of this Session's edits to this file aren't in it any more: it changed since.")
                        .padding(.trailing, theme.spacing.xs)
                }
                if !diff.isEmpty {
                    button("Previous Change", "chevron.up") { files.showChange(-1) }
                    button("Next Change", "chevron.down") { files.showChange(1) }
                }
            }
            button(files.wholeFile ? "Fold Unchanged Lines" : "Show Whole File",
                   files.wholeFile ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down",
                   help: files.wholeFile ? "Show only the changes and the lines around them" : "Show the unchanged lines too") {
                files.wholeFile.toggle()
            }
            button("Open File", "doc.text", help: "Open the file as it is, in a tab of its own") { files.openFile() }
        }
    }

    private func button(_ title: String, _ symbol: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
            .environment(\.chromeCircle, theme.controls.send)
            .help(help ?? title)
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
