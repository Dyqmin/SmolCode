import AppCore
import Foundation
import Layouts
import Observation
import Runners

/// Plan mode and proposed plans (ADR 0072): `/plan`, the comments on a plan until it's answered, and the answer. The mode itself is a part
/// of the driver (`HarnessPlanMode`).
@MainActor @Observable
final class PlanCoordinator {
    struct Needs {
        var selected: @MainActor () -> SessionID?
        var runsInTerminal: @MainActor (SessionID) -> Bool
        /// A rewind waits for its prompt: what's hidden isn't answered.
        var isRewound: @MainActor (SessionID) -> Bool
        /// Puts words that didn't go out back in the Session's composer.
        var giveBack: @MainActor (String, SessionID) -> Void
    }

    /// Comments on a proposed plan, per Session, until it's answered.
    private var reviews: [SessionID: PlanReview] = [:]

    /// Plans found in the transcripts of Sessions without a runtime: from before the app was started. A runtime takes its Session's over.
    private var found: [SessionID: ProposedPlan] = [:]
    /// Their answers are on the way, and the transcripts don't have them yet.
    @ObservationIgnored private var answering: Set<SessionID> = []
    /// Counts looks, so that only the last one's result counts.
    @ObservationIgnored private var looks: [SessionID: Int] = [:]

    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let prompts: PromptCoordinator
    @ObservationIgnored private let shellCommands: ShellCommandStore
    @ObservationIgnored private let toggles: ToggleState
    @ObservationIgnored private let motion: MotionSettings
    @ObservationIgnored private let needs: Needs

    init(harnesses: HarnessRegistry, processes: RuntimeCoordinator, prompts: PromptCoordinator, shellCommands: ShellCommandStore, toggles: ToggleState,
         motion: MotionSettings, needs: Needs) {
        self.harnesses = harnesses
        self.processes = processes
        self.prompts = prompts
        self.shellCommands = shellCommands
        self.toggles = toggles
        self.motion = motion
        self.needs = needs
    }

    func isPlanMode(_ id: SessionID?) -> Bool { id.map { harnesses.driver(of: $0).planMode?.isPlanMode($0) == true } ?? false }

    /// `/plan [text]`: toggles plan mode; with text, enters it and sends the text.
    func command(_ args: String, in id: SessionID) async {
        let text = args.trimmingCharacters(in: .whitespacesAndNewlines)
        await harnesses.driver(of: id).planMode?.setPlanMode(text.isEmpty ? !isPlanMode(id) : true, for: id)
        if !text.isEmpty { await prompts.send(shellCommands.take(into: text, for: id), to: id) }
    }

    // MARK: Proposed plans

    /// The Session's plan waiting for an answer, if any.
    func pending(in id: SessionID?) -> ProposedPlan? {
        guard let id else { return nil }
        if let runtime = processes[id] { return runtime.proposedPlan }
        return needs.isRewound(id) ? nil : found[id]
    }

    /// The Sessions without a runtime that have a plan waiting, as far as they were opened.
    var foundSessions: Set<SessionID> { Set(found.keys.filter { processes[$0] == nil && !needs.isRewound($0) }) }

    /// The open transcript changed: is there a plan in it that waits? Only without a runtime, which knows by itself. Also takes one away that was
    /// answered elsewhere.
    func transcriptChanged(_ id: SessionID) {
        guard processes[id] == nil, let mode = harnesses.driver(of: id).planMode, found[id] != nil || mode.isPlanMode(id) else { return }
        looks[id, default: 0] += 1
        let look = looks[id]
        Task { [weak self] in
            let plan = await mode.waitingPlan(of: id)
            guard let self, looks[id] == look, processes[id] == nil, !answering.contains(id), found[id] != plan else { return }
            found[id] = plan
        }
    }

    /// Before a start: from here on the runtime has the plan, and loses it to whatever is sent.
    func handOver(to runtime: SessionRuntime) {
        if let plan = found.removeValue(forKey: runtime.sessionID) { runtime.reopen(plan) }
    }

    /// The comments on a pending plan.
    func comments(on plan: ProposedPlan, in id: SessionID?) -> [PlanComment] {
        guard let id, let review = reviews[id], review.plan == plan else { return [] }
        return review.comments
    }

    func add(_ comment: PlanComment, to plan: ProposedPlan, in id: SessionID) {
        if reviews[id]?.plan != plan { reviews[id] = PlanReview(plan: plan) }
        reviews[id]?.comments.append(comment)
    }

    func removeComment(_ comment: UUID, in id: SessionID) { reviews[id]?.comments.removeAll { $0.id == comment } }

    /// What the card's buttons do here; nil: the harness has no plan mode.
    func choices(in id: SessionID) -> PlanChoices? {
        let driver = harnesses.driver(of: id)
        return driver.planMode.map { plans in
            let next = plans.modeAfterPlan(of: id)
            // Only what gives the agent more room than going back does.
            return PlanChoices(acceptSummary: "Start, in \(next.name). \(driver.summary(of: next))",
                               modes: [.auto, .acceptEdits].filter { driver.modes.contains($0) && $0.freedom > next.freedom })
        }
    }

    /// Answers a proposed plan. `revise` has the user's note; the comments go with it.
    func answer(_ answer: PlanAnswer, to plan: ProposedPlan, in id: SessionID) async {
        guard pending(in: id) == plan, let mode = harnesses.driver(of: id).planMode else { return }
        // One nothing waits for goes at once: a second click mustn't answer it again.
        let closed = processes[id]?.closePlan() ?? found.removeValue(forKey: id)
        answering.insert(id)
        defer { answering.remove(id) }
        var full = answer
        if case .revise(let note) = answer { full = .revise(ReviewText.revision(comments(on: plan, in: id), note: note)) }
        // Revising too: there's nothing to read here until the next plan, which comes with a card of its own.
        if isShown, needs.selected() == id { hide() }
        if let message = await mode.answer(full, to: plan, in: id), await !prompts.answer(message, givesBack: false, in: id) {
            // It's still to be answered, with its comments.
            await mode.setPlanMode(true, for: id)
            if let closed { if let runtime = processes[id] { runtime.reopen(closed) } else { found[id] = closed } }
            if case .revise(let note) = answer, !note.isEmpty { needs.giveBack(note, id) }
            return
        }
        if reviews[id]?.plan == plan { reviews[id] = nil }
    }

    // MARK: The Plan view, on the main surface

    static let surface = 2

    var isShown: Bool { toggles.selected("mainSurface") == Self.surface }

    func show() { motion.animate { toggles.select(Self.surface, in: "mainSurface") } }

    /// Back to the transcript, or the terminal if its process runs.
    func hide() {
        let terminalRunning = needs.selected().map(needs.runsInTerminal) == true
        motion.animate { toggles.select(terminalRunning ? 1 : 0, in: "mainSurface") }
    }
}
