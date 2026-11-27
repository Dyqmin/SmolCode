import Highlighting
import Layouts
import ReadModel
import SwiftUI

/// The diff view (component `diffView`): every file the Session changed, one wash card per tool call, on
/// the main surface next to the transcript and the terminal. Read-only; built from the JSONL
/// (`FileChanges`), so there are no line numbers (an Edit records the snippet, not its position).
struct DiffView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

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
    }

    private func list(_ changes: [FileChange]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.spacing.l) {
                    summary(changes)
                    ForEach(changes) { FileChangeView(change: $0).id($0.path) }
                }
                .frame(maxWidth: 960, alignment: .leading)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            }
            .contentMargins(.top, insets.safeTop + insets.top + 12, for: .scrollContent)
            .contentMargins(.bottom, insets.bottom + 12, for: .scrollContent)
            .ignoresSafeArea(.container, edges: .top)
            .onAppear {
                if let focus = model.changesFocus { proxy.scrollTo(focus, anchor: .top) }
            }
            .onChange(of: model.changesFocus) { _, focus in
                if let focus { proxy.scrollTo(focus, anchor: .top) }
            }
        }
    }

    private func summary(_ changes: [FileChange]) -> some View {
        HStack(spacing: 8) {
            Text("\(changes.count) file\(changes.count == 1 ? "" : "s") changed").font(.headline)
            DiffCounts(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed })
            Spacer()
            Button("Back to Transcript", action: model.closeChanges).buttonStyle(.wash).keyboardShortcut(.cancelAction)
        }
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

/// One file: its name and path, then each tool call's change in order.
struct FileChangeView: View {
    let change: FileChange

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(URL(fileURLWithPath: change.path).lastPathComponent).font(.body.weight(.semibold))
                Text(URL(fileURLWithPath: change.path).deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                DiffCounts(added: change.added, removed: change.removed)
            }
            ForEach(change.edits) { EditView(edit: $0, language: CodeLanguage(path: change.path)) }
        }
    }
}

struct EditView: View {
    let edit: FileEdit
    let language: CodeLanguage?
    static let previewLines = 300
    @State private var showAll = false
    /// Highlighted lines of the old and new snippets, computed once off the main thread.
    @State private var colored: (old: [AttributedString], new: [AttributedString])?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let note {
                Label(note, systemImage: edit.failed ? "xmark.octagon.fill" : "info.circle")
                    .font(.caption).foregroundStyle(edit.failed ? Color(nsColor: .systemRed) : .secondary)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            }
            let lines = showAll ? edit.lines : Array(edit.lines.prefix(Self.previewLines))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { DiffLineView(line: lines[$0], colored: coloredText(lines[$0])) }
            }
            .padding(.vertical, 6)
            .textSelection(.enabled)
            if edit.lines.count > Self.previewLines, !showAll {
                Button("Show all \(edit.lines.count) lines") { showAll = true }
                    .buttonStyle(.wash).padding(10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: 10, tint: edit.failed ? .red : nil, opacity: 0.04)
        .opacity(edit.failed ? 0.75 : 1)
        .task(id: edit.id) {
            guard let language, colored == nil else { return }
            let (old, new) = (edit.oldText, edit.newText)
            colored = await Task.detached(priority: .utility) {
                (SyntaxHighlighting.lines(old, language: language), SyntaxHighlighting.lines(new, language: language))
            }.value
        }
    }

    private func coloredText(_ line: DiffLine) -> AttributedString? {
        guard let colored else { return nil }
        let source = line.kind == .removed ? colored.old : colored.new
        return source.indices.contains(line.index) ? source[line.index] : nil
    }

    private var note: String? {
        if edit.failed { return "Not applied: the tool call failed" }
        if edit.kind == .write { return "Written as a whole file (its earlier content isn't in the transcript)" }
        if edit.replaceAll { return "Replaced every occurrence" }
        return nil
    }
}

struct DiffLineView: View {
    let line: DiffLine
    var colored: AttributedString? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker).foregroundStyle(color).frame(width: 10)
            Text(line.text.isEmpty ? AttributedString(" ") : (colored ?? AttributedString(line.text)))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 12).padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .accessibilityLabel("\(spoken) \(line.text)")
    }

    private var marker: String { switch line.kind { case .added: "+"; case .removed: "−"; case .context: " " } }
    private var color: Color {
        switch line.kind { case .added: Color(nsColor: .systemGreen); case .removed: Color(nsColor: .systemRed); case .context: .secondary }
    }
    private var background: Color {
        switch line.kind {
        case .added: Color(nsColor: .systemGreen).opacity(0.12)
        case .removed: Color(nsColor: .systemRed).opacity(0.12)
        case .context: .clear
        }
    }
    private var spoken: String { switch line.kind { case .added: "added"; case .removed: "removed"; case .context: "" } }
}
