import Highlighting
import Layouts
import ReadModel
import SwiftUI

/// The diff view (component `diffView`): every file the Session changed, on the main surface next to the
/// transcript and the terminal. Built from the JSONL (`FileChanges`), numbered from the files on disk where
/// the snippet is still there. One flat lazy list of rows, so only what's on screen exists, and lines take
/// comments that go with the next message (ADR 0071).
struct DiffView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme
    @State private var folded: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var editing: DiffCommentTarget?

    var body: some View {
        Group {
            if let changes = model.changes {
                if changes.isEmpty {
                    ContentUnavailableView("No changes", systemImage: "doc.text.magnifyingglass",
                                           description: Text("This Session hasn't edited or written any files."))
                } else {
                    list(changes)
                }
            } else {
                ProgressView()
            }
        }
        .onChange(of: model.transcript?.generation) { if model.showsChanges { Task { await model.loadChanges() } } }
        .onChange(of: model.selectedSessionID) { editing = nil }
    }

    private func list(_ changes: [FileChange]) -> some View {
        let rows = [DiffRow(id: "summary", kind: .summary)]
            + DiffRows.build(changes, folded: folded, expanded: expanded,
                             comments: model.pendingDiffComments, editing: editing?.anchor)
        return DiffTable(rows: rows, insets: insets, focus: model.changesFocus,
                         hosted: { [model, theme] r in
                             AnyView(row(for: r, changes: changes)
                                .frame(maxWidth: 960, alignment: .leading)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 24)
                                .environment(model)
                                .environment(\.theme, theme))
                         },
                         comment: { path, line, anchor in beginComment(path: path, line: line, anchor: anchor) })
            .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private func row(for row: DiffRow, changes: [FileChange]) -> some View {
        switch row.kind {
        case .summary:
            summary(changes).padding(.bottom, theme.spacing.l)
        case .file(let change):
            FileHeaderView(change: change, folded: folded.contains(change.path)) {
                motion { folded.formSymmetricDifference([change.path]) }
            }
            .padding(.top, 14).padding(.bottom, 6)
        case .note(let edit):
            EditNoteView(edit: edit)
        case .line:
            EmptyView()  // drawn by DiffTable
        case .showAll(let edit):
            Button("Show all \(edit.lines.count) lines") { motion { _ = expanded.insert(edit.id) } }
                .buttonStyle(.wash).padding(10)
        case .gap:
            Color.clear.frame(height: 10)
        case .comment(let comment):
            DiffCommentView(comment: comment) { model.removeDiffComment(comment.id) }
        case .editor:
            if let target = editing {
                DiffCommentEditor(target: target) { text in
                    model.addDiffComment(DiffComment(path: target.path, line: target.line, lineText: target.lineText,
                                                     text: text, anchor: target.anchor))
                    editing = nil
                } cancel: {
                    editing = nil
                }
            }
        }
    }

    private func beginComment(path: String, line: DiffLine, anchor: String) {
        motion {
            editing = DiffCommentTarget(path: path, line: line.newNumber ?? line.oldNumber, lineText: line.text, anchor: anchor)
        }
    }

    private func motion(_ change: () -> Void) { model.motion.animate(theme, change) }

    private func summary(_ changes: [FileChange]) -> some View {
        HStack(spacing: 8) {
            Text("\(changes.count) file\(changes.count == 1 ? "" : "s") changed").font(.headline)
            DiffCounts(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed })
            Spacer()
            Button("Back to Transcript", action: model.closeChanges).buttonStyle(.wash).keyboardShortcut(.cancelAction)
        }
    }
}

/// Where a comment being written goes.
struct DiffCommentTarget: Equatable {
    var path: String
    var line: Int?
    var lineText: String
    var anchor: String
}

/// One row of the diff view. Ids are stable: a file's header is its path (the transcript's "Show diff"
/// scrolls to it), a line is `<edit id>/<index>`.
struct DiffRow: Identifiable {
    enum Kind {
        case summary
        case file(FileChange)
        case note(FileEdit)
        case line(path: String, edit: FileEdit, index: Int)
        case showAll(FileEdit)
        case gap
        case comment(DiffComment)
        case editor
    }
    var id: String
    var kind: Kind
}

enum DiffRows {
    static let previewLines = 300

    static func build(_ changes: [FileChange], folded: Set<String>, expanded: Set<String>,
                      comments: [DiffComment], editing: String?) -> [DiffRow] {
        let byAnchor = Dictionary(grouping: comments, by: \.anchor)
        var rows: [DiffRow] = []
        for change in changes {
            rows.append(DiffRow(id: change.path, kind: .file(change)))
            guard !folded.contains(change.path) else { continue }
            for (n, edit) in change.edits.enumerated() {
                if n > 0 { rows.append(DiffRow(id: edit.id + "/gap", kind: .gap)) }
                if EditNoteView.note(edit) != nil { rows.append(DiffRow(id: edit.id + "/note", kind: .note(edit))) }
                let long = edit.lines.count > previewLines && !expanded.contains(edit.id)
                for i in 0..<(long ? previewLines : edit.lines.count) {
                    let id = edit.id + "/" + String(i)
                    rows.append(DiffRow(id: id, kind: .line(path: change.path, edit: edit, index: i)))
                    for c in byAnchor[id] ?? [] { rows.append(DiffRow(id: c.id.uuidString, kind: .comment(c))) }
                    if editing == id { rows.append(DiffRow(id: "editor", kind: .editor)) }
                }
                if long { rows.append(DiffRow(id: edit.id + "/more", kind: .showAll(edit))) }
            }
        }
        return rows
    }
}

struct DiffCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("+\(added)").foregroundStyle(Color(nsColor: .systemGreen))
            Text("−\(removed)").foregroundStyle(Color(nsColor: .systemRed))
        }
        .font(.callout.weight(.medium)).monospacedDigit()
        .accessibilityElement()
        .accessibilityLabel("\(added) lines added, \(removed) removed")
    }
}

/// A file's name and folder; clicking folds its edits.
struct FileHeaderView: View {
    let change: FileChange
    let folded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? -90 : 0))
                Text(URL(fileURLWithPath: change.path).lastPathComponent).font(.body.weight(.semibold))
                Text(URL(fileURLWithPath: change.path).deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                DiffCounts(added: change.added, removed: change.removed)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(URL(fileURLWithPath: change.path).lastPathComponent), \(folded ? "folded" : "expanded")")
    }
}

struct EditNoteView: View {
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
                .font(.caption).foregroundStyle(edit.failed ? Color(nsColor: .systemRed) : .secondary)
                .padding(.horizontal, 12).padding(.vertical, 4)
        }
    }
}

/// A comment under its line, waiting to go with the next message.
struct DiffCommentView: View {
    let comment: DiffComment
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text([comment.line.map { "Line \($0)" }, "Added to prompt"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: remove) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).font(.caption)
                    .help("Remove this comment").accessibilityLabel("Remove comment")
            }
            Text(comment.text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .padding(.horizontal, 56).padding(.vertical, 8)
    }
}

/// "Tell Claude what to change": Return adds the comment, Shift-Return starts a new line, Escape cancels.
struct DiffCommentEditor: View {
    let target: DiffCommentTarget
    let add: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(target.line.map { "Line \($0)" } ?? "Comment").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Tell Claude what to change", text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.callout).lineLimit(1...8)
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                            text += "\n"
                        } else {
                            submit()
                        }
                        return .handled
                    }
                    .onExitCommand(perform: cancel)
                Button(action: submit) { Image(systemName: "arrow.up") }
                    .buttonStyle(.washCircleProminent).controlSize(.small)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Add to your next message (Return)").accessibilityLabel("Add comment")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor.opacity(0.6)))
        .padding(.horizontal, 56).padding(.vertical, 8)
        // After the row is in the window: focusing in onAppear is too early, and the composer keeps the keys.
        .task { try? await Task.sleep(for: .milliseconds(120)); focused = true }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(trimmed)
    }
}
