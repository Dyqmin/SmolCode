import Files
import Layouts
import SwiftUI

/// The shown file's path as segments (ADR 0113): each opens a list of its folder (the file's own segment, of the
/// folder it's in), with the folders on the way to the file open and the file marked. Choosing a file opens it.
struct PathBar: View {
    let files: FilesModel
    let path: String
    @Environment(\.theme) private var theme

    private var parts: [String] { path.split(separator: "/").map(String.init) }

    var body: some View {
        if files.kind == .changes || path.hasPrefix("/") {
            // No folders to list: Changes has no tree, and a file outside the folder isn't in it (ADR 0145).
            Text((path as NSString).abbreviatingWithTildeInPath)
                .font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.textSecondary)
                .lineLimit(1).truncationMode(.head)
                .padding(.horizontal, theme.spacing.xs)
                .help(path)
        } else {
            segmentsBar
        }
    }

    private var segmentsBar: some View {
        // Leading when it fits; scrolled to its end (the file's name) when it doesn't.
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                segments
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear { proxy.scrollTo(path, anchor: .trailing) }
            .onChange(of: path) { proxy.scrollTo(path, anchor: .trailing) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Path")
    }

    private var segments: some View {
            HStack(spacing: 0) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, name in
                    if i > 0 {
                        Text("/").font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.textQuaternary)
                    }
                    let last = i == parts.count - 1
                    PathSegment(files: files, name: name, current: path, last: last,
                                folder: last ? parts.dropLast().joined(separator: "/")
                                             : parts.prefix(i + 1).joined(separator: "/"))
                }
            }
            .id(path)
    }
}

private struct PathSegment: View {
    let files: FilesModel
    let name: String
    let current: String
    let last: Bool
    /// The folder its list shows ("" is the Session's folder).
    let folder: String
    @Environment(\.theme) private var theme
    @State private var hovering = false
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Text(name).font(.uiMono(size: theme.type.uiCaption))
                .foregroundStyle(last || hovering || showing ? .textPrimary : .textSecondary)
                .lineLimit(1)
                .padding(.horizontal, theme.spacing.xs).padding(.vertical, theme.spacing.xxs)
                .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                    .fill(Color.primary.opacity(showing ? Wash.on : hovering ? Wash.hover : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(last ? "Files beside \(name)" : "Files in \(name)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            FolderList(files: files, folder: folder, current: current) { showing = false }
        }
    }
}

/// A folder's contents as a small tree: folders open in place, a file opens in a tab.
struct FolderList: View {
    let files: FilesModel
    let folder: String
    let current: String
    let done: () -> Void
    @Environment(\.theme) private var theme
    @State private var expanded: Set<String>

    init(files: FilesModel, folder: String, current: String, done: @escaping () -> Void) {
        self.files = files
        self.folder = folder
        self.current = current
        self.done = done
        // The folders between this one and the shown file start open.
        var open: Set<String> = []
        var up = (current as NSString).deletingLastPathComponent
        while up.count > folder.count, up.hasPrefix(folder) {
            open.insert(up)
            up = (up as NSString).deletingLastPathComponent
        }
        _expanded = State(initialValue: open)
    }

    private struct Row: Identifiable {
        let entry: FileEntry
        let path: String
        let depth: Int
        var id: String { path }
    }

    private var rows: [Row] {
        var out: [Row] = []
        func add(_ path: String, _ depth: Int) {
            for entry in files.children(of: path) {
                let path = entry.path(in: path)
                out.append(Row(entry: entry, path: path, depth: depth))
                if entry.isFolder, expanded.contains(path) { add(path, depth + 1) }
            }
        }
        add(folder, 0)
        return out
    }

    private var rowHeight: CGFloat { theme.controls.icon + theme.spacing.xxs }

    var body: some View {
        let rows = rows
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        FolderListRow(entry: row.entry, depth: row.depth, current: row.path == current,
                                      open: expanded.contains(row.path),
                                      ignored: files.gitStatus.isIgnored(row.path), height: rowHeight) {
                            if row.entry.isFolder {
                                if expanded.contains(row.path) { expanded.remove(row.path) } else { expanded.insert(row.path) }
                            } else {
                                files.open(row.path)
                                done()
                            }
                        }
                    }
                }
                .padding(theme.spacing.xs)
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
        .frame(width: 300)  // raw: the list's width, about the desktop app's
        .frame(height: min(CGFloat(max(rows.count, 1)) * rowHeight + theme.spacing.s, 360))  // raw: at most ~14 rows
    }
}

struct FolderListRow: View {
    let entry: FileEntry
    let depth: Int
    let current: Bool
    let open: Bool
    /// Git ignores it: dimmed, as in the tree.
    let ignored: Bool
    let height: CGFloat
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacing.xs) {
                Image(systemName: "chevron.right")
                    .font(.ui(size: theme.type.uiCaption, weight: .semibold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .opacity(entry.isFolder ? 1 : 0)
                    .frame(width: theme.spacing.m)
                let dark = colorScheme == .dark
                Image(nsImage: entry.isFolder ? FileIcons.folder(dark: dark) : FileIcons.image(for: entry.name, dark: dark))
                    .frame(width: theme.spacing.ml)
                    .opacity(ignored ? 0.5 : 1)  // raw: as in the tree
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(ignored ? .textTertiary : .textPrimary)
                Spacer(minLength: 0)
            }
            .font(.ui(size: theme.type.uiSmall))
            .foregroundStyle(.textSecondary)
            .padding(.leading, theme.spacing.xs + CGFloat(depth) * theme.spacing.m)
            .padding(.trailing, theme.spacing.s)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                .fill(Color.primary.opacity(current ? Wash.on : hovering ? Wash.hover : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(entry.name + (ignored ? ", ignored by git" : ""))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityValue(entry.isFolder ? (open ? "expanded" : "collapsed") : "")
    }
}
