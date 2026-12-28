import AppCore
import Layouts
import SwiftUI

/// What waits to go with the next message, above the field: each kind with its own look and its own way out.
struct ComposerAttachments: View {
    var body: some View {
        ImageAttachments()
        ShellAttachments()
        QuoteAttachments()
        CommentAttachments()
    }
}

/// Images waiting to go with the next message, as thumbnails above the field (ADR 0170).
private struct ImageAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let images = model.composer.images(of: model.selectedSessionID)
        if !images.isEmpty {
            PromptImageStrip(images: images, alignment: .leading) { image in
                if let id = model.selectedSessionID { model.composer.removeImage(image.id, for: id) }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, theme.spacing.s)
                .transition(.opacity)
        }
    }
}

/// The `!` commands that will go with the next message, as small pills above the text bar (ADR 0068).
private struct ShellAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let attached = model.shellCommands.attached(to: model.selectedSessionID)
        if !attached.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: theme.spacing.s) {
                    ForEach(attached) { shell in
                        HStack(spacing: theme.spacing.xs) {
                            Image(systemName: shell.run.failed ? "xmark.octagon.fill" : "terminal")
                                .foregroundStyle(shell.run.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.textSecondary))
                            Text(shell.command).font(.uiMono(size: theme.type.uiCaption)).lineLimit(1)
                                .frame(maxWidth: 220, alignment: .leading)
                            RemoveButton(help: "Don't send this output", accessibilityLabel: "Remove \(shell.command)") {
                                model.shellCommands.remove(shell.id)
                            }
                        }
                        .font(.ui(.caption))
                        .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
                        .background(Color.primary.opacity(0.08), in: Capsule(style: .continuous))
                    }
                    Text("goes with your next message").font(.ui(.caption)).foregroundStyle(.textTertiary).fixedSize()
                }
                .padding(.horizontal, theme.spacing.s)
            }
            .transition(.opacity)
        }
    }
}

/// Quotes from replies waiting to go with the next message (ADR 0110).
private struct QuoteAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let quotes = model.composer.quotes(of: model.selectedSessionID)
        let excerpts = model.composer.excerpts(of: model.selectedSessionID)
        if !quotes.isEmpty || !excerpts.isEmpty {
            VStack(spacing: theme.spacing.xs) {
                ForEach(quotes.indices, id: \.self) { i in
                    QuoteChip(text: quotes[i]) {
                        if let id = model.selectedSessionID { model.composer.removeQuote(at: i, for: id) }
                    }
                }
                // Code attached as context (ADR 0117).
                ForEach(excerpts) { excerpt in
                    QuoteChip(text: excerpt.text,
                              place: (excerpt.path as NSString).lastPathComponent + ":" + CommentLines.short(excerpt.line, excerpt.lastLine),
                              show: { model.showCode(excerpt.path, line: excerpt.line) }) {
                        if let id = model.selectedSessionID { model.composer.removeExcerpt(excerpt.id, for: id) }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

/// Comments on lines in the Files panel waiting to go with the next message (ADR 0114).
private struct CommentAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let comments = model.composer.comments(of: model.selectedSessionID)
        if !comments.isEmpty {
            VStack(spacing: theme.spacing.xs) {
                ForEach(comments) { comment in
                    CommentChip(comment: comment, show: { model.showCode(comment.path, line: comment.line) },
                                remove: { if let id = model.selectedSessionID { model.composer.removeComment(comment.id, for: id) } })
                }
            }
            .transition(.opacity)
        }
    }
}

/// A waiting code comment: where (file and line), the comment, × to drop it. Clicking it shows the line.
private struct CommentChip: View {
    let comment: CodeComment
    let show: () -> Void
    let remove: () -> Void
    @Environment(\.theme) private var theme

    private var place: String {
        (comment.path as NSString).lastPathComponent + ":" + CommentLines.short(comment.line, comment.lastLine)
    }
    private var oneLine: String { comment.text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            Image(systemName: "text.bubble").foregroundStyle(.textSecondary)
            Text(place).font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textSecondary).lineLimit(1).fixedSize()
            Text(oneLine).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            RemoveButton(help: "Don't send this comment", accessibilityLabel: "Remove comment", action: remove)
        }
        .font(.ui(.callout))
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: show)
        .help(comment.path + ", " + CommentLines.label(comment.line, comment.lastLine).lowercased())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Comment on " + place + ": " + comment.text)
    }
}
