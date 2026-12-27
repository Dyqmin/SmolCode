import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// "Goal · 42 min" under the field, while the Session has one that isn't met; a click shows it.
struct GoalButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        @Bindable var model = model
        if let goal = model.goals[id] {
            Button { model.goalWork.isShown.toggle() } label: {
                HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                    Image(systemName: "target")
                    if goal.state == .running {
                        TimelineView(.everyMinute) { _ in
                            HStack(spacing: theme.spacing.xs) {
                                Text("Goal · \(GoalText.short(model.goals.worked(id)))")
                                if let limit = model.planWarning(for: id) {
                                    Text("· \(limit.short) \(limit.share)").foregroundStyle(UsageLevel.critical.fill)
                                        .accessibilityLabel("\(limit.name) \(limit.share) used")
                                }
                            }
                            .monospacedDigit()
                        }
                    } else {
                        Text(Self.label(goal.state))
                    }
                }
            }
            .buttonStyle(ControlPillStyle(on: model.goalWork.isShown))
            .fixedSize()
            .help(goal.objective)
            .popover(isPresented: Bindable(model.goalWork).isShown, arrowEdge: .top) { GoalPanel(id: id).themedPresentation(theme) }
        }
    }

    static func label(_ state: SessionGoal.State) -> String {
        switch state {
        case .waiting: "Goal starts after this turn"
        case .running: "Goal"
        case .paused: "Goal paused"
        case .met: "Goal met"
        }
    }
}

private struct GoalPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var edited: String?
    private static let limits: [TimeInterval] = [1800, 3600, 7200, 4 * 3600, 8 * 3600]

    var body: some View {
        if let goal = model.goals[id] {
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                Text(GoalButton.label(goal.state)).fontWeight(.medium)
                if let edited {
                    TextField("What should be true when it’s done?", text: Binding(get: { edited }, set: { self.edited = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...8).onSubmit(save)
                } else {
                    ScrollView { Text(goal.objective).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
                }
                if case .paused(let reason?, _) = goal.state {
                    Text("Paused because \(reason).").foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if goal.isOpen, let limit = model.planWarning(for: id) {
                    Text("\(limit.name): \(limit.share) used. \(limit.reset). The goal pauses if it runs out.")
                        .foregroundStyle(UsageLevel.critical.fill).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    TimelineView(.everyMinute) { _ in
                        Text("Worked \(GoalText.summary(worked: model.goals.worked(id), turns: goal.turns))").monospacedDigit().foregroundStyle(.textSecondary)
                    }
                    Spacer(minLength: theme.spacing.m)
                    if goal.state != .met {
                        Picker("Limit", selection: Binding(get: { goal.limit }, set: { model.goalWork.limit(id, to: $0) })) {
                            Text("No limit").tag(TimeInterval?.none)
                            Divider()
                            ForEach(Self.limits, id: \.self) { Text("Pauses after \(GoalText.duration($0))").tag(TimeInterval?.some($0)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                HStack(spacing: theme.spacing.s) {
                    Button("End Goal") { act { await model.goalWork.end(id) } }.buttonStyle(.wash)
                    Spacer(minLength: theme.spacing.m)
                    if edited != nil {
                        Button("Cancel") { edited = nil }.buttonStyle(.wash)
                        Button("Save", action: save).buttonStyle(.washProminent)
                    } else {
                        Button("Edit") { edited = goal.objective }.buttonStyle(.wash)
                        if goal.isOpen {
                            Button("Pause") { act { await model.goalWork.pause(id) } }.buttonStyle(.wash)
                                .help("The running turn finishes first. Stop ends it at once.")
                        } else {
                            Button("Resume") { act { await model.goalWork.resume(id) } }.buttonStyle(.washProminent)
                        }
                    }
                }
            }
            .font(.ui(size: theme.type.ui))
            .padding(theme.spacing.m)
            .frame(width: 400)
        }
    }

    private func save() {
        let text = (edited ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        edited = nil
        Task { await model.goalWork.edit(text, of: id) }
    }

    private func act(_ work: @escaping @MainActor () async -> Void) {
        model.goalWork.isShown = false
        Task { await work() }
    }
}

/// How a goal came to rest, under the last row it wrote.
struct GoalOutcomeView: View {
    let outcome: GoalOutcome
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.xs) {
            Image(systemName: outcome.isMet ? "target" : "pause.circle")
            Text(outcome.text).fixedSize(horizontal: false, vertical: true)
            Text("· " + GoalText.summary(worked: outcome.worked, turns: outcome.turns)).foregroundStyle(.textTertiary).fixedSize()
        }
        .font(.reply(size: theme.type.secondary))
        .foregroundStyle(.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, theme.spacing.l)
        .accessibilityElement(children: .combine)
    }
}
