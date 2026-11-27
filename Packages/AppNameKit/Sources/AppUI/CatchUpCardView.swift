import ReadModel
import SwiftUI

/// "Since you last looked": shown first when a Session opens, built deterministically (ADR 0017).
struct CatchUpCardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    static let listLimit = 5

    var body: some View {
        if let card = model.catchUp {
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                HStack {
                    Label("Since you last looked", systemImage: "clock.arrow.circlepath").font(.headline)
                    Spacer()
                    Button("Done", action: model.dismissCatchUp).keyboardShortcut(.cancelAction).accessibilityHint("Marks it as seen")
                }
                if let message = card.lastMessage {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.endsWithQuestion ? "Claude asks" : "Last message").font(.caption).foregroundStyle(.secondary)
                        Text(message).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                HStack(alignment: .top, spacing: theme.spacing.l) {
                    if !card.filesChanged.isEmpty {
                        list(title: "\(card.filesChanged.count) file\(card.filesChanged.count == 1 ? "" : "s") changed",
                             items: card.filesChanged.map { (URL(fileURLWithPath: $0).lastPathComponent, nil as Bool?) }, status: false)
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
            .padding(theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(theme.spacing.m)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Since you last looked")
        }
    }

    private func list(title: String, items: [(String, Bool?)], status: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(items.prefix(Self.listLimit).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 4) {
                    if status {
                        switch item.1 {
                        case true?: Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityLabel("passed")
                        case false?: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed")
                        case nil: Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).accessibilityLabel("no result yet")
                        }
                    }
                    Text(item.0).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
            }
            if items.count > Self.listLimit {
                Text("and \(items.count - Self.listLimit) more").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
