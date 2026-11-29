import Layouts
import ReadModel
import SwiftUI

/// "Since you last looked": shown first when a Session opens, built deterministically (ADR 0017).
struct CatchUpCardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    static let listLimit = 5

    var body: some View {
        if let card = model.catchUp {
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Since you last looked", systemImage: "clock.arrow.circlepath")
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: model.dismissCatchUp) { Image(systemName: "xmark") }
                        .buttonStyle(.washCircle)
                        .keyboardShortcut(.cancelAction)
                        .help("Done (Esc)")
                        .accessibilityLabel("Done").accessibilityHint("Marks it as seen")
                }
                if let message = card.lastMessage {
                    VStack(alignment: .leading, spacing: theme.spacing.xs) {
                        if card.endsWithQuestion {
                            Text("Claude asks").font(.caption.weight(.medium)).foregroundStyle(ThemeColor.needsYou.color)
                        }
                        InlineText(MarkdownBlocks.plainSummary(message, preferLast: card.endsWithQuestion)).lineLimit(3).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                if !card.filesChanged.isEmpty || !card.commands.isEmpty {
                    HStack(alignment: .top, spacing: theme.spacing.l) {
                        if !card.filesChanged.isEmpty {
                            files(card.filesChanged)
                        }
                        if !card.commands.isEmpty {
                            // Failures first: they're what needs attention.
                            let ordered = card.commands.filter { $0.passed == false } + card.commands.filter { $0.passed != false }
                            list(title: "\(card.commands.count) command\(card.commands.count == 1 ? "" : "s")"
                                    + (card.failedCommands > 0 ? ", \(card.failedCommands) failed" : ""),
                                 items: ordered.map { ($0.command, $0.passed) }, status: true)
                        }
                    }
                }
            }
            .padding(theme.spacing.ml)
            .frame(maxWidth: .infinity, alignment: .leading)
            .floatingGlass(theme)
            .readableColumn(theme)
            .padding(.top, theme.spacing.s)
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Since you last looked")
        }
    }

    /// Changed files open the Changes view at that file.
    private func files(_ paths: [String]) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Text("\(paths.count) file\(paths.count == 1 ? "" : "s") changed").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(paths.prefix(Self.listLimit)), id: \.self) { path in
                Button { model.showChanges(focus: path) } label: {
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.system(size: theme.type.uiSmall, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .underline(false)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.surface == .ink ? theme.palette.color(\.link) : Color(nsColor: .linkColor))
                .help("Show the changes to \(path)")
            }
            if paths.count > Self.listLimit {
                Button("and \(paths.count - Self.listLimit) more") { model.showChanges() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func list(title: String, items: [(String, Bool?)], status: Bool) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(items.prefix(Self.listLimit).enumerated()), id: \.offset) { _, item in
                HStack(spacing: theme.spacing.xs) {
                    if status {
                        switch item.1 {
                        case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("passed")
                        case false?: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed")
                        case nil: Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).accessibilityLabel("no result yet")
                        }
                    }
                    Text(item.0).font(.system(size: theme.type.uiSmall, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
            }
            if items.count > Self.listLimit {
                Text("and \(items.count - Self.listLimit) more").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
