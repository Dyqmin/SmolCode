import ReadModel
import SwiftUI

/// The card a turn ends with (ADR 0143): the agent's recap, then the one decision it leaves the user and the
/// answers to click. Quiet like an answered question: a faint wash, no motion. A click sends the answer's label
/// as the next prompt; typing anything else in the composer works just as well.
struct NextStepCard: View {
    let step: NextStep
    /// Sends an answer. Nil where nothing can be sent (previews).
    var answer: ((String) -> Void)?
    /// Set on the first click, so a second click can't send twice before the prompt lands.
    @State private var sent = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Label(step.blocked ? "Waiting for your answer" : "Next step", systemImage: "arrow.turn.down.right")
                .font(.ui(.caption)).foregroundStyle(.secondary)
            if !step.recap.isEmpty {
                Text(step.recap)
                    .font(.reply(size: theme.type.secondary)).lineSpacing(3).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let question = step.question {
                Text(question)
                    .font(.ui(size: theme.type.secondary, weight: .medium))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !step.answers.isEmpty {
                HStack(spacing: theme.spacing.s) {
                    ForEach(step.answers.indices, id: \.self) { i in
                        answerButton(step.answers[i], primary: i == 0)
                    }
                }
                .padding(.top, theme.spacing.xs)
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.bubble, opacity: 0.04)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(step.blocked ? "Next step, waiting for your answer" : "Next step")
    }

    @ViewBuilder
    private func answerButton(_ a: NextStep.Answer, primary: Bool) -> some View {
        let button = Button(a.label) {
            guard !sent, let answer else { return }
            sent = true
            answer(a.label)
        }
        .disabled(answer == nil || sent)
        .help("Sends “\(a.label)” to Claude")
        if primary { button.buttonStyle(.washProminent) } else { button.buttonStyle(.wash) }
    }
}
