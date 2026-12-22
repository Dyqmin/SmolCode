import Layouts
import SwiftUI

/// Writing a code comment under its line (ADR 0114): "Line N", the field, and the button that adds it to the
/// prompt. Return adds it, Esc cancels; an existing comment is edited in the same card.
struct CommentEditorCard: View {
    /// "Line 14" or "Lines 16–18".
    let label: String
    let save: (String) -> Void
    let cancel: () -> Void
    @State private var text: String
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    init(label: String, text: String = "", save: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.label = label
        self.save = save
        self.cancel = cancel
        _text = State(initialValue: text)
    }

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Text(label).font(.ui(.caption)).foregroundStyle(.textSecondary)
            HStack(alignment: .bottom, spacing: theme.spacing.s) {
                TextField("Add a comment", text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.ui(.body))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { if !empty { save(text) } }
                    .onKeyPress(.escape) {
                        cancel()
                        return .handled
                    }
                Button { save(text) } label: { Image(systemName: "text.bubble") }
                    .buttonStyle(.plain).foregroundStyle(empty ? .textTertiary : .textSecondary)
                    .disabled(empty)
                    .help("Add to prompt (Return)")
                    .accessibilityLabel("Add to prompt")
            }
        }
        .commentCard(theme, raised: true)
        .task {
            // After the card is in the window: focusing earlier is ignored.
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
    }
}

/// A code comment waiting in the composer, under its line: "Line N · Added to prompt" and the text; hovering
/// shows edit and remove.
struct CommentCard: View {
    let comment: CodeComment
    let edit: () -> Void
    let remove: () -> Void
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Text(CommentLines.label(comment.line, comment.lastLine) + " · Added to prompt").font(.ui(.caption)).foregroundStyle(.textSecondary)
            HStack(alignment: .lastTextBaseline, spacing: theme.spacing.s) {
                Text(comment.text).font(.ui(.body)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: theme.spacing.xxs) {
                    Button(action: edit) { Image(systemName: "pencil") }.help("Edit").accessibilityLabel("Edit comment")
                    Button(action: remove) { Image(systemName: "trash") }.help("Remove").accessibilityLabel("Remove comment")
                }
                .buttonStyle(.chromeGhost).environment(\.chromeCircle, theme.controls.icon)
                .opacity(hovering ? 1 : 0)
            }
        }
        .commentCard(theme, raised: false)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Comment on " + CommentLines.label(comment.line, comment.lastLine).lowercased())
    }
}

private extension View {
    /// A comment's card: a hairline edge, a faint wash; a little stronger while being written.
    func commentCard(_ theme: Theme, raised: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.medium, style: .continuous)
        return padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(raised ? 0.06 : 0.03)))
            .overlay(shape.strokeBorder(Color.primary.opacity(raised ? 0.2 : 0.12)))
    }
}
