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
    }

    /// Comments on a proposed plan, per Session, until it's answered.
    private var reviews: [SessionID: PlanReview] = [:]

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
    func pending(in id: SessionID?) -> ToolPermissionRequest? {
        id.flatMap { processes[$0] }?.pendingRequests.first(where: \.isPlanApproval)
    }

    /// The comments on a pending plan.
    func comments(on requestID: String, in id: SessionID?) -> [PlanComment] {
        guard let id, let review = reviews[id], review.requestID == requestID else { return [] }
        return review.comments
    }

    func add(_ comment: PlanComment, to request: ToolPermissionRequest, in id: SessionID) {
        if reviews[id]?.requestID != request.requestID {
            reviews[id] = PlanReview(requestID: request.requestID, plan: request.planText)
        }
        reviews[id]?.comments.append(comment)
    }

    func removeComment(_ comment: UUID, in id: SessionID) { reviews[id]?.comments.removeAll { $0.id == comment } }

    /// Answers a proposed plan.
    func decide(_ decision: PlanDecision, on request: ToolPermissionRequest, in id: SessionID) async {
        guard let rt = processes[id], let mode = harnesses.driver(of: id).planMode else { return }
        switch decision {
        case .accept:
            await rt.respond(request, .allow(request))
        case .acceptAnd(let next):
            await rt.respond(request, mode.acceptance(of: request, then: next))
        case .revise(let note):
            let message = ReviewText.revision(comments(on: request.requestID, in: id), note: note)
            await rt.respond(request, .deny(message: message.isEmpty ? "The user wants to keep planning." : message))
        case .reject:
            await rt.respond(request, .deny(message: "The user rejected the plan."))
            await rt.interrupt()
        }
        reviews[id] = nil
        // Accepting leaves plan mode (the CLI switches); revising and rejecting stay in it.
        if !decision.isRevise, decision != .reject { mode.planEnded(id) }
        if isShown, !decision.isRevise, needs.selected() == id { hide() }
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
