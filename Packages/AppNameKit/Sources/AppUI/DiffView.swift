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
    @State private var highlights = DiffHighlights()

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
        .onChange(of: model.selectedSessionID) { editing = nil; highlights = DiffHighlights() }
    }

    private func list(_ changes: [FileChange]) -> some View {
        let rows = DiffRows.build(changes, folded: folded, expanded: expanded,
                                  comments: model.pendingDiffComments, editing: editing?.anchor)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    summary(changes).padding(.bottom, theme.spacing.l)
                    ForEach(rows) { row(for: $0).id($0.id) }
                }
                .frame(maxWidth: 960, alignment: .leading)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            }
            .contentMargins(.top, insets.safeTop + insets.top + 12, for: .scrollContent)
            .contentMargins(.bottom, insets.bottom + 12, for: .scrollContent)
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                if let focus = model.changesFocus { proxy.scrollTo(focus, anchor: .center) }
            }
            .onChange(of: model.changesFocus) { _, focus in
                if let focus { proxy.scrollTo(focus, anchor: .center) }
            }
        }
    }

    @ViewBuilder private func row(for row: DiffRow) -> some View {
        switch row.kind {
        case .file(let change):
            FileHeaderView(change: change, folded: folded.contains(change.path)) {
                motion { folded.formSymmetricDifference([change.path]) }
            }
            .padding(.top, 14).padding(.bottom, 6)
        case .note(let edit):
            EditNoteView(edit: edit)
        case .line(let path, let edit, let index):
            DiffLineView(line: edit.lines[index], colored: highlights.line(edit, index: index, path: path),
                         numbered: edit.startLine != nil, failed: edit.failed) {
                beginComment(path: path, line: edit.lines[index], anchor: row.id)
            }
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

/// Highlighted lines per edit, computed off the main thread the first time one of its rows shows.
@MainActor @Observable
final class DiffHighlights {
    @MainActor @Observable
    final class Box {
        var lines: (old: [AttributedString], new: [AttributedString])?
    }

    @ObservationIgnored private var boxes: [String: Box] = [:]

    func line(_ edit: FileEdit, index: Int, path: String) -> AttributedString? {
        guard let language = CodeLanguage(path: path) else { return nil }
        let box: Box
        if let existing = boxes[edit.id] {
            box = existing
        } else {
            box = Box()
            boxes[edit.id] = box
            let (old, new) = (edit.oldText, edit.newText)
            Task { [box] in
                box.lines = await Task.detached(priority: .utility) {
                    (SyntaxHighlighting.lines(old, language: language), SyntaxHighlighting.lines(new, language: language))
                }.value
            }
        }
        guard let colored = box.lines else { return nil }
        let line = edit.lines[index]
        let source = line.kind == .removed ? colored.old : colored.new
        return source.indices.contains(line.index) ? source[line.index] : nil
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

/// One diff line: old and new numbers (when known), the marker, the code. The pointer over it shows a `+`
/// that opens a comment editor under it; so does clicking the numbers.
struct DiffLineView: View {
    let line: DiffLine
    var colored: AttributedString? = nil
    var numbered = false
    var failed = false
    var comment: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if numbered {
                HStack(spacing: 0) {
                    number(line.oldNumber)
                    number(line.newNumber)
                }
                .overlay(alignment: .leading) {
                    if hovering, let comment {
                        Button(action: comment) {
                            Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 18, height: 16)
                                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        .buttonStyle(.plain).help("Comment on this line").accessibilityLabel("Comment on this line")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { comment?() }
            }
            Text(marker).foregroundStyle(color).frame(width: 10)
                .overlay(alignment: .leading) {
                    if !numbered, hovering, let comment {
                        Button(action: comment) { Image(systemName: "plus.bubble.fill").foregroundStyle(Color.accentColor) }
                            .buttonStyle(.plain).help("Comment on this line").accessibilityLabel("Comment on this line")
                    }
                }
            Text(line.text.isEmpty ? AttributedString(" ") : (colored ?? AttributedString(line.text)))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 12).padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .opacity(failed ? 0.6 : 1)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([spoken, (line.newNumber ?? line.oldNumber).map { "line \($0)" }, line.text]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
        .accessibilityAction(named: "Comment") { comment?() }
    }

    private func number(_ n: Int?) -> some View {
        Text(n.map(String.init) ?? "").foregroundStyle(.tertiary).monospacedDigit()
            .frame(width: 36, alignment: .trailing)
    }

    private var marker: String { switch line.kind { case .added: "+"; case .removed: "−"; case .context: " " } }
    private var color: Color {
        switch line.kind { case .added: Color(nsColor: .systemGreen); case .removed: Color(nsColor: .systemRed); case .context: .secondary }
    }
    private var background: Color {
        switch line.kind {
        case .added: Color(nsColor: .systemGreen).opacity(0.12)
        case .removed: Color(nsColor: .systemRed).opacity(0.12)
        case .context: Color.primary.opacity(0.03)
        }
    }
    private var spoken: String { switch line.kind { case .added: "added"; case .removed: "removed"; case .context: "" } }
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
        .onAppear { focused = true }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(trimmed)
    }
}
