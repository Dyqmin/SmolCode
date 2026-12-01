import Highlighting
import Layouts
import ReadModel
import SwiftUI

/// The changes sheet (component `diffView`, ADR 0095): over the content panel's trailing side, a tab per file the
/// Session changed with its counts, the file's path, and its edits. Built from the JSONL (`FileChanges`),
/// numbered from the files on disk where the snippet is still there. Read-only: diff comments were dropped.
struct DiffView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme
    @State private var selected: String?
    @State private var expanded: Set<String> = []

    static let maxWidth: CGFloat = 720

    var body: some View {
        if model.changesOpen {
            sheet
                .frame(width: max(min(Self.maxWidth, insets.width - 2 * theme.spacing.m), 0))
                .frame(maxHeight: .infinity)
                .raisedPanel(theme)
                .padding(.trailing, theme.spacing.m).padding(.bottom, theme.spacing.m).padding(.top, theme.spacing.xs)
                .transition(.move(edge: .trailing).combined(with: .opacity))
                .onChange(of: model.transcript?.generation) { Task { await model.loadChanges() } }
                .onChange(of: model.changesFocus, initial: true) { _, path in if let path { selected = path } }
        }
    }

    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: theme.spacing.s) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(model.changes ?? []) { change in
                            FileTab(change: change, selected: change.path == current?.path) { selected = change.path }
                        }
                    }
                }
                Button { model.closeChanges() } label: { Label("Close", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.chrome)
                    .keyboardShortcut(.cancelAction)
                    .help("Close the changes (Esc)")
            }
            .padding(.leading, theme.spacing.m).padding(.trailing, theme.spacing.m).padding(.top, theme.spacing.m)
            if let current {
                Text(ReviewText.relative(current.path, to: model.selectedSessionFolder))
                    .font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)
                    .padding(.horizontal, theme.spacing.l).padding(.vertical, theme.spacing.s)
            }
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        if let changes = model.changes {
            if let current {
                DiffTable(rows: DiffRows.build(current, expanded: expanded), insets: FloatingInsets(), focus: nil,
                          hosted: { [model, theme] r in
                              AnyView(row(for: r).environment(model).environment(\.theme, theme))
                          })
                    .id(current.path)
            } else {
                ContentUnavailableView(changes.isEmpty ? "No changes" : "Pick a file", systemImage: "doc.text.magnifyingglass",
                                       description: Text(changes.isEmpty ? "This Session hasn't edited or written any files." : ""))
            }
        } else {
            ProgressView()
        }
    }

    /// The chosen file, else the first.
    private var current: FileChange? {
        let changes = model.changes ?? []
        return changes.first { $0.path == selected } ?? changes.first
    }

    @ViewBuilder private func row(for row: DiffRow) -> some View {
        switch row.kind {
        case .note(let edit):
            EditNoteView(edit: edit)
        case .line:
            EmptyView()  // drawn by DiffTable
        case .showAll(let edit):
            Button("Show all \(edit.lines.count) lines") { model.motion.animate(theme) { _ = expanded.insert(edit.id) } }
                .buttonStyle(.wash).padding(theme.spacing.m)
        case .gap:
            Color.clear.frame(height: 10)
        }
    }
}

/// One file as a tab: its name and counts; the selected one has a wash.
private struct FileTab: View {
    let change: FileChange
    let selected: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacing.s) {
                Text(URL(fileURLWithPath: change.path).lastPathComponent).font(.uiMono(size: theme.type.uiSmall))
                    .foregroundStyle(selected ? .primary : .secondary)
                DiffCounts(added: change.added, removed: change.removed).font(.uiMono(size: theme.type.uiCaption))
            }
            .padding(.horizontal, theme.spacing.m + theme.spacing.xxs)
            .frame(minHeight: theme.controls.bar + theme.spacing.xs)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(change.path)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One row of a file's diff. Ids are stable: a line is `<edit id>/<index>`.
struct DiffRow: Identifiable {
    enum Kind {
        case note(FileEdit)
        case line(path: String, edit: FileEdit, index: Int)
        case showAll(FileEdit)
        case gap
    }
    var id: String
    var kind: Kind
}

enum DiffRows {
    static let previewLines = 300

    static func build(_ change: FileChange, expanded: Set<String>) -> [DiffRow] {
        var rows: [DiffRow] = []
        for (n, edit) in change.edits.enumerated() {
            if n > 0 { rows.append(DiffRow(id: edit.id + "/gap", kind: .gap)) }
            if EditNoteView.note(edit) != nil { rows.append(DiffRow(id: edit.id + "/note", kind: .note(edit))) }
            let long = edit.lines.count > previewLines && !expanded.contains(edit.id)
            for i in 0..<(long ? previewLines : edit.lines.count) {
                rows.append(DiffRow(id: edit.id + "/" + String(i), kind: .line(path: change.path, edit: edit, index: i)))
            }
            if long { rows.append(DiffRow(id: edit.id + "/more", kind: .showAll(edit))) }
        }
        return rows
    }
}

struct DiffCounts: View {
    @Environment(\.theme) private var theme
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            Text("+\(added)").foregroundStyle(theme.palette.color(\.added))
            Text("−\(removed)").foregroundStyle(theme.palette.color(\.removed))
        }
        .monospacedDigit()
        .accessibilityElement()
        .accessibilityLabel("\(added) lines added, \(removed) removed")
    }
}

struct EditNoteView: View {
    @Environment(\.theme) private var theme
    let edit: FileEdit

    static func note(_ edit: FileEdit) -> String? {
        if edit.failed { return "Not applied: the tool call failed" }
        if edit.kind == .write { return "Written as a whole file (its earlier content isn't in the transcript)" }
        if edit.replaceAll { return "Replaced every occurrence" }
        return nil
    }

    var body: some View {
        if let note = Self.note(edit) {
            Label(note, systemImage: edit.failed ? "xmark.octagon.fill" : "info.circle")
                .font(.ui(.caption)).foregroundStyle(edit.failed ? Color(nsColor: .systemRed) : .secondary)
                .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
        }
    }
}
