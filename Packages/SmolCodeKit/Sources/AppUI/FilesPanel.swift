import Files
import Layouts
import SwiftUI

/// The Files panel (component `filesPanel`, ADR 0112, 0113): a header across the panel (the open files' tabs, the
/// shown file's path as segments), then a read-only code viewer and, trailing, the Session folder's tree with a
/// filter, which can be hidden. No width while closed; both edges resize.
struct FilesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage("filesPanelWidth") private var width: Double = 640
    @AppStorage("filesTreeWidth") private var treeWidth: Double = 260
    @AppStorage("filesTreeShown") private var treeShown = true

    @State private var shownWidth: CGFloat = .infinity

    /// Below this the panel shows a note instead of the viewer and tree.
    static let minWidth: CGFloat = 280

    var body: some View {
        if model.filesPanelOpen, let folder = model.selectedSessionFolder {
            ContentPanel {
                if shownWidth < Self.minWidth {
                    // Too narrow beside the Session's panel: say so instead of squeezing the tree.
                    ContentUnavailableView("Not enough room", systemImage: "arrow.left.and.right",
                                           description: Text("Widen the window or hide the sidebar (⌘B) to see the files."))
                } else {
                    VStack(spacing: 0) {
                        FilesHeader(files: model.files, treeShown: $treeShown, find: model.findInFiles) { model.filesPanelOpen = false }
                        Hairline()
                        HStack(spacing: 0) {
                            FileViewerPane(files: model.files, treeShown: treeShown).frame(maxWidth: .infinity)
                            if treeShown {
                                Hairline(axis: .vertical)
                                    .overlay { PanelResizeHandle(width: $treeWidth, range: 180...480) }
                                // No minimums inside: the panel takes exactly the width it's offered.
                                FileTreePane(files: model.files).frame(width: min(treeWidth, shownWidth / 2))
                            }
                        }
                        // Fills the panel even with no file open and the tree hidden, so the header stays on top.
                        .frame(maxHeight: .infinity)
                    }
                }
            }
            // Its remembered width when there's room; it narrows before the Session's panel does (the stack's
            // `PanelRow` fills bounded panels first) and never makes the window overflow.
            .frame(minWidth: 0, maxWidth: width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shownWidth = $0 }
            .panelResizeEdge(width: $width, range: 480...1400)
            .codeThemed()
            .task(id: folder) { model.files.attach(folder) }
            .onDisappear { model.files.detach() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Files")
        }
    }
}

/// Across the top of the panel: the tabs with the tree's toggle and the close button, then the shown file's path
/// as segments (each lists its folder) with the file's actions.
struct FilesHeader: View {
    let files: FilesModel
    @Binding var treeShown: Bool
    /// Opens Find in Files (ADR 0118).
    let find: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.xs) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(files.tabs) { tab in
                            FileViewerTab(path: tab.path, selected: tab.path == files.selected,
                                          select: { files.select(tab.path) }, close: { files.close(tab.path) })
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                Spacer(minLength: 0)
                Button(action: find) { Label("Find in Files", systemImage: "text.magnifyingglass") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .environment(\.chromeCircle, theme.controls.send)
                    .help("Search the files' text (⌘⇧F)")
                Button { treeShown.toggle() } label: {
                    Label(treeShown ? "Hide File Tree" : "Show File Tree", systemImage: "sidebar.right")
                }
                .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                .environment(\.chromeCircle, theme.controls.send)
                .help(treeShown ? "Hide the file tree" : "Show the file tree")
                Button(action: close) { Label("Close Files", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .environment(\.chromeCircle, theme.controls.send)
                    .help("Close the Files panel (⌘⇧E)")
            }
            if let path = files.selected {
                HStack(spacing: theme.spacing.s) {
                    PathBar(files: files, path: path)
                    Spacer(minLength: 0)
                    actions(path)
                }
                .padding(.leading, theme.spacing.s)
            }
        }
        .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.m).padding(.bottom, theme.spacing.xs)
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
                                   description: Text(treeShown ? "Choose a file in the tree." : "Show the file tree to choose a file."))
        }
    }

    @ViewBuilder private func content(_ file: FilesModel.OpenFile) -> some View {
        switch file.content {
        // One code view while a tab's text is read again: switching tabs must not rebuild it (each rebuilt
        // NSTextView kept ~2 MB).
        case nil, .text?:
            let text = { if case .text(let text)? = file.content { text } else { "" } }()
            CodeTextView(id: file.path, version: file.version, text: text,
                         spans: file.content == nil ? nil : file.spans,
                         cards: cards(file.path, text: text),
                         reveal: files.reveal.flatMap { $0.path == file.path ? ($0.line, $0.token) : nil },
                         onAddComment: model.selectedSessionID == nil ? nil : { lines in
                             editing = nil
                             draft = (file.path, lines)
                         },
                         onAttach: model.selectedSessionID == nil ? nil : { lines, selected in
                             model.attachExcerpt(path: file.path, lines: lines, text: selected)
                         })
        case .binary?:
            note("Binary file", "doc", "This file isn't text.", file.path)
        case .tooLarge(let bytes)?:
            note("Too large to show", "doc", ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                 + " (up to " + ByteCountFormatter.string(fromByteCount: Int64(FileContent.limit), countStyle: .file) + " is shown).",
                 file.path)
        case .unreadable(let message)?:
            note("Can't read this file", "exclamationmark.triangle", message, file.path)
        }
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

    private func note(_ title: String, _ symbol: String, _ detail: String, _ path: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            Button("Open in Default App") { files.openInDefaultApp(path) }.buttonStyle(.wash)
        }
    }
}

/// An open file's tab: its file-type icon and name (the tree's icon, font and size), the selected one washed. Hovering shows × over the name's end,
/// the name fading out under it; the tab keeps its width, with no room set aside for ×.
private struct FileViewerTab: View {
    let path: String
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var hoveringClose = false

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Image(nsImage: FileIcons.image(for: name, dark: colorScheme == .dark))
            Text(name).font(.ui(size: theme.type.ui))  // the tree's size and font
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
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
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .overlay(alignment: .trailing) {
                if hovering {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                            .frame(width: theme.controls.icon - theme.spacing.xs, height: theme.controls.icon - theme.spacing.xs)
                            .background(Circle().fill(Color.primary.opacity(hoveringClose ? 0.12 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain).foregroundStyle(hoveringClose ? .primary : .secondary)
                    .onHover { hoveringClose = $0 }
                    .padding(.trailing, theme.spacing.xs)
                    .help("Close \(name)")
                }
            }
            .contentShape(Capsule(style: .continuous))
            .onTapGesture(perform: select)
            .onHover { hovering = $0 }
            .help(path)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
            .accessibilityAction(named: "Close", close)
    }
}

/// The filter field over the tree or the matches.
struct FileTreePane: View {
    @Bindable var files: FilesModel
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @FocusState private var filterFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.spacing.xs) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                    TextField("Filter files", text: $files.query)
                        .textFieldStyle(.plain)
                        .focused($filterFocused)
                        .onSubmit { if let first = files.results.first { files.open(first.path) } }
                        .onKeyPress(.escape) {
                            guard !files.query.isEmpty else { return .ignored }
                            files.query = ""
                            return .handled
                        }
                    if !files.query.isEmpty {
                        Button { files.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                            .accessibilityLabel("Clear filter")
                    }
                }
            .padding(.horizontal, theme.spacing.s)
            .frame(minHeight: theme.controls.bar)
            .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
            .padding(theme.spacing.m)
            if files.tree == nil, files.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !files.query.isEmpty, files.results.isEmpty {
                Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FileOutline(files: files, onAttach: model.selectedSessionID == nil ? nil : { model.attachFile($0) })
            }
            if files.listing?.truncated == true {
                Text("Showing the first \(FileListing.walkLimit.formatted()) files")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                    .padding(theme.spacing.s)
            }
        }
        .onAppear { filterFocused = files.tabs.isEmpty }
    }
}
