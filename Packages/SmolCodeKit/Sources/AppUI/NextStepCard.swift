import ReadModel
import SwiftUI

/// The card a turn ends with (ADR 0143): the agent's recap, then the one decision it leaves the user and the
/// answers to click. Quiet: a hairline outline, no motion; the close button hides it until a later turn ends with another. A click sends the answer's label
/// as the next prompt; typing anything else in the composer works just as well.
struct NextStepCard: View {
    let step: NextStep
    /// Sends an answer. Nil where nothing can be sent (previews).
    var answer: ((String) -> Void)?
    /// Closes the card. Nil where it can't be closed (previews).
    var dismiss: (() -> Void)? = nil
    /// Set on the first click, so a second click can't send twice before the prompt lands.
    @State private var sent = false
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            // Only a blocked turn gets a caption: the card's place at the end already says what it is.
            if step.blocked {
                Label("Waiting for your answer", systemImage: "arrow.turn.down.right")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
            if !step.recap.isEmpty {
                Text(step.recap)
                    .font(.reply(size: theme.type.secondary)).lineSpacing(3).foregroundStyle(.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let question = step.question {
                Text(question)
                    .font(.reply(size: theme.type.secondary))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, theme.spacing.xs)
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
        // Room on the trailing side for the close button, so the recap never runs under it.
        .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.xxl).padding(.vertical, theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1).allowsHitTesting(false))
        .overlay(alignment: .topTrailing) {
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                }
                .buttonStyle(.washCircle)
                .help("Close").accessibilityLabel("Close next step")
                .padding(theme.spacing.s)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(step.blocked ? "Next step, waiting for your answer" : "Next step")
    }

    @ViewBuilder
    private func answerButton(_ a: NextStep.Answer, primary: Bool) -> some View {
        let button = Button {
            guard !sent, let answer else { return }
            sent = true
            answer(a.label)
        } label: {
            HStack(spacing: theme.spacing.s) {
                Text(a.label)
                // ⌘↩ on an empty composer sends the first answer (the composer owns the shortcut).
                if primary, answer != nil {
                    HStack(spacing: theme.spacing.xxs) { KeyCap("⌘", onFill: true); KeyCap("↩", onFill: true) }
                }
            }
        }
        .disabled(answer == nil || sent)
        .help(primary ? "Sends “\(a.label)” to Claude (⌘↩ with an empty message field)" : "Sends “\(a.label)” to Claude")
        if primary { button.buttonStyle(.washProminent) } else { button.buttonStyle(.wash) }
    }
}

/// An earlier turn's next step, opened (ADR 0148): the recap, then the answers it offered. Nothing to click: the
/// turn has moved on.
struct PastNextStepView: View {
    let step: NextStep
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            if !step.recap.isEmpty {
                Text(step.recap)
                    .font(.reply(size: theme.type.secondary)).lineSpacing(3).foregroundStyle(.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(step.answers.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                    Text("•")
                    Text(step.answers[i].label).textSelection(.enabled)
                }
                .font(.reply(size: theme.type.secondary)).foregroundStyle(.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, theme.spacing.l)
    }
}
