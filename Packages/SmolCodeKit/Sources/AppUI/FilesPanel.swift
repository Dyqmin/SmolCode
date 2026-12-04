import Files
import Layouts
import SwiftUI

/// The Files panel (component `filesPanel`, ADR 0112): beside the Session, a read-only code viewer with a tab per
/// open file, and the Session folder's tree with a filter. No width while closed; both edges resize.
struct FilesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage("filesPanelWidth") private var width: Double = 640
    @AppStorage("filesTreeWidth") private var treeWidth: Double = 260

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
                    HStack(spacing: 0) {
                        FileViewerPane(files: model.files).frame(maxWidth: .infinity)
                        Divider()
                            .overlay { PanelResizeHandle(width: $treeWidth, range: 180...480) }
                        // No minimums inside: the panel takes exactly the width it's offered.
                        FileTreePane(files: model.files).frame(width: min(treeWidth, shownWidth / 2))
                    }
                }
            }
            // Its remembered width when there's room; it narrows before the Session's panel does (the stack's
            // `PanelRow` fills bounded panels first) and never makes the window overflow.
            .frame(minWidth: 0, maxWidth: width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shownWidth = $0 }
            .overlay(alignment: .leading) {
                PanelResizeHandle(width: $width, range: 480...1400).offset(x: -theme.spacing.m / 2 - theme.spacing.s / 2)
            }
            .task(id: folder) { model.files.attach(folder) }
            .onDisappear { model.files.detach() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Files")
        }
    }
}

/// Tabs, the open file's path with actions, and its contents (or why they aren't shown).
private struct FileViewerPane: View {
    let files: FilesModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if files.tabs.isEmpty {
                ContentUnavailableView("No file open", systemImage: "doc.text",
                                       description: Text("Choose a file in the tree."))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(files.tabs) { tab in
                            FileViewerTab(path: tab.path, selected: tab.path == files.selected,
                                          select: { files.select(tab.path) }, close: { files.close(tab.path) })
                        }
                    }
                    .padding(.horizontal, theme.spacing.m)
                }
                .padding(.top, theme.spacing.m)
                if let file = files.selectedFile {
                    header(file.path)
                    Divider()
                    content(file).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func header(_ path: String) -> some View {
        HStack(spacing: theme.spacing.s) {
            Text(path).font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Menu {
                Button("Open in Default App") { files.openInDefaultApp(path) }
                Button("Reveal in Finder") { files.revealInFinder(path) }
                Divider()
                Button("Copy Path") { files.copyPath(path, relative: false) }
                Button("Copy Relative Path") { files.copyPath(path, relative: true) }
            } label: {
                Label("File actions", systemImage: "ellipsis")
            }
            .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.chrome)
            .fixedSize()
            .help("Open, reveal or copy the path")
        }
        .padding(.leading, theme.spacing.l).padding(.trailing, theme.spacing.m).padding(.vertical, theme.spacing.xs)
    }

    @ViewBuilder private func content(_ file: FilesModel.OpenFile) -> some View {
        switch file.content {
        // One code view while a tab's text is read again: switching tabs must not rebuild it (each rebuilt
        // NSTextView kept ~2 MB).
        case nil, .text?:
            CodeTextView(id: file.path, version: file.version,
                         text: { if case .text(let text)? = file.content { text } else { "" } }(),
                         spans: file.content == nil ? nil : file.spans)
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

/// An open file's tab: its name in monospace; the selected one has a wash; × closes (shown on hover and for the
/// selected tab).
private struct FileViewerTab: View {
    let path: String
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Button(action: select) {
                Text((path as NSString).lastPathComponent).font(.uiMono(size: theme.type.uiSmall))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            Button(action: close) { Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary)
                .opacity(selected || hovering ? 1 : 0)
                .accessibilityLabel("Close \((path as NSString).lastPathComponent)")
        }
        .padding(.leading, theme.spacing.m + theme.spacing.xxs).padding(.trailing, theme.spacing.s)
        .frame(minHeight: theme.controls.bar + theme.spacing.xs)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
        .contentShape(Capsule(style: .continuous))
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .help(path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The filter field (and the panel's close button) over the tree or the matches.
private struct FileTreePane: View {
    @Bindable var files: FilesModel
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @FocusState private var filterFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.spacing.s) {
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
                Button { model.filesPanelOpen = false } label: { Label("Close Files", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.chrome)
                    .help("Close the Files panel (⌘⇧E)")
            }
            .padding(theme.spacing.m)
            if files.tree == nil, files.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !files.query.isEmpty, files.results.isEmpty {
                Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FileOutline(files: files)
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
