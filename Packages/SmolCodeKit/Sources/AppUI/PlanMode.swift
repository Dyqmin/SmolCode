import AppCore
import Foundation
import Runners

/// A plan Claude proposed (`ExitPlanMode`) and the comments on it, until it's answered (ADR 0072).
struct PlanReview: Equatable, Sendable {
    var requestID: String
    var plan: String
    var comments: [PlanComment] = []
}

/// How the user answers a proposed plan.
enum PlanDecision: Equatable, Sendable {
    /// Allow; the CLI then switches the mode to `default`.
    case accept
    /// Allow and switch to this mode for the rest of the Session (`auto`, `acceptEdits`).
    case acceptAnd(mode: String)
    /// Keep planning: deny with the comments and the note.
    case revise(note: String)
    /// Deny and stop the turn.
    case reject
}

extension ToolPermissionRequest {
    /// The plan's Markdown (`input.plan`).
    var planText: String { input["plan"]?.stringValue ?? "" }

    /// The plan's first heading, else its first line.
    var planTitle: String {
        let lines = planText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { $0.hasPrefix("#") } ?? lines.first { !$0.isEmpty } ?? "Plan"
        // Plain text: the card shows it as a title, so Markdown marks go.
        return line.drop { $0 == "#" }.filter { !"`*_".contains($0) }.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: Plan mode

extension AppModel {
    static let planSurface = 2

    func isPlanMode(_ id: SessionID?) -> Bool { id.map(harnesses.claude.isPlanMode) ?? false }

    /// `/plan [text]`: toggles plan mode; with text, enters it and sends the text.
    func planCommand(args: String) async {
        guard let id = selectedSessionID else { return }
        let text = args.trimmingCharacters(in: .whitespacesAndNewlines)
        await harnesses.claude.setPlanMode(text.isEmpty ? !isPlanMode(id) : true, for: id)
        if !text.isEmpty { await send(selectedSessionID.map { shellCommands.take(into: text, for: $0) } ?? text) }
    }

    /// The CLI reported a mode: leaving plan by any path (an accepted plan, the phone) ends the wish to start
    /// in it.
    func notePermissionMode(_ mode: String, for id: SessionID) {
        if mode != "plan" { harnesses.claude.planEnded(id) }
    }

    // MARK: Proposed plans

    /// The selected Session's plan waiting for an answer, if any.
    var pendingPlanRequest: ToolPermissionRequest? {
        selectedRuntime?.pendingRequests.first(where: \.isPlanApproval)
    }

    /// The comments on a pending plan.
    func planComments(_ requestID: String) -> [PlanComment] {
        guard let id = selectedSessionID, let review = planReviews[id], review.requestID == requestID else { return [] }
        return review.comments
    }

    func addPlanComment(_ comment: PlanComment, to request: ToolPermissionRequest) {
        guard let id = selectedSessionID else { return }
        if planReviews[id]?.requestID != request.requestID {
            planReviews[id] = PlanReview(requestID: request.requestID, plan: request.planText)
        }
        planReviews[id]?.comments.append(comment)
    }

    func removePlanComment(_ commentID: UUID) {
        guard let id = selectedSessionID else { return }
        planReviews[id]?.comments.removeAll { $0.id == commentID }
    }

    /// Opens the Plan view on the main surface.
    func showPlan() {
        motion.animate { toggles.select(Self.planSurface, in: "mainSurface") }
    }

    var showsPlan: Bool { toggles.selected("mainSurface") == Self.planSurface }

    /// Back to the transcript, or the terminal if its process runs.
    func closePlan() {
        let terminalRunning = selectedSessionID.flatMap { terminals[$0]?.isProcessRunning } == true
        motion.animate { toggles.select(terminalRunning ? 1 : 0, in: "mainSurface") }
    }

    /// Answers a proposed plan (ADR 0072).
    func decide(_ decision: PlanDecision, on request: ToolPermissionRequest) async {
        guard let id = selectedSessionID, let rt = runtimes[id] else { return }
        let comments = planComments(request.requestID)
        switch decision {
        case .accept:
            await rt.respond(request, .allow(request))
        case .acceptAnd(let mode):
            // The mode change rides on the answer, so it lands after the CLI's own switch to `default`.
            let update: JSONValue = ["type": "setMode", "mode": .string(mode), "destination": "session"]
            await rt.respond(request, .allowAndUpdate(updatedInput: request.input, permissions: [update]))
        case .revise(let note):
            let message = ReviewText.revision(comments, note: note)
            await rt.respond(request, .deny(message: message.isEmpty ? "The user wants to keep planning." : message))
        case .reject:
            await rt.respond(request, .deny(message: "The user rejected the plan."))
            await rt.interrupt()
        }
        planReviews[id] = nil
        // Accepting leaves plan mode (the CLI switches); revising and rejecting stay in it.
        if !decision.isRevise, decision != .reject { harnesses.claude.planEnded(id) }
        if showsPlan, !decision.isRevise { closePlan() }
    }
}

extension PlanDecision {
    var isRevise: Bool { if case .revise = self { true } else { false } }
}
