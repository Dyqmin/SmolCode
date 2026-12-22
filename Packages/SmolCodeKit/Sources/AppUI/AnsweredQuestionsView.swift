import Layouts
import SwiftUI

/// Questions Claude asked and the answers given (ADR 0107), like the desktop app: each question, its answer
/// under it, in one quiet card.
struct AnsweredQuestionsView: View {
    let items: [RowContent.QuestionItem]
    let answered: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                if i > 0 { Hairline() }
                VStack(alignment: .leading, spacing: theme.spacing.xs) {
                    Text(items[i].question).font(.ui(size: theme.type.secondary)).fixedSize(horizontal: false, vertical: true)
                    Text(items[i].answer ?? (answered ? "Skipped" : "Not answered"))
                        .font(.ui(size: theme.type.secondary))
                        .foregroundStyle(items[i].answer == nil ? .textTertiary : .textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.bubble, opacity: 0.04)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(items.count == 1 ? "Claude's question" : "Claude's questions")
    }
}
