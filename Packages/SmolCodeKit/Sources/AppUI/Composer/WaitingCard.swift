import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

/// The first thing the Session waits for, an approval, a question or a plan, above the composer (ADR 0092): opaque, so the transcript scrolling
/// under it can't show through, and in the same place every time, so answering moves nothing in the transcript.
struct WaitingCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    /// Nil for a plan from before the app was started.
    let runtime: SessionRuntime?
    let waiting: SessionRuntime.Waiting
    /// The nested Session that asks, when it isn't the one shown (ADR 0206).
    var from: (title: String, open: () -> Void)? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
        card
            .background(shape.fill(theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor)))
            .shadow(color: .black.opacity(theme.isDarkInk ? 0.4 : 0.12), radius: 16, y: 6)
    }

    @ViewBuilder private var card: some View {
        switch waiting {
        case .request(let request):
            ApprovalCardView(request: request, agent: model.agentName(id),
                             reason: runtime?.inFlight.last(where: { !$0.text.isEmpty })?.text ?? request.description,
                             respond: { decision in if let runtime { Task { await model.prompts.respond(request, decision, in: runtime) } } }, from: from)
        case .plan(let plan):
            ProposedPlanCard(plan: plan, agent: model.agentName(id), choices: model.plans.choices(in: id), actions: PlanCardActions(
                open: { model.plans.show() },
                commentCount: { model.plans.comments(on: plan, in: id).count },
                answer: { answer in Task { await model.plans.answer(answer, to: plan, in: id) } }), from: from)
        }
    }
}

/// While a proposed plan waits and the Plan view isn't showing, a link to it (ADR 0072). The mode itself shows
/// under the field (ADR 0103).
struct OpenPlanLink: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.selectedSessionID, model.plans.isPlanMode(id), model.plans.pending(in: model.selectedSessionID) != nil, !model.plans.isShown {
            Button(action: model.plans.show) { Label("Open plan", systemImage: "list.bullet.clipboard") }
                .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(Color(nsColor: .linkColor))
                .accessibilityAddTraits(.isLink)
                .padding(.horizontal, theme.spacing.s)
                .transition(.opacity)
        }
    }
}
