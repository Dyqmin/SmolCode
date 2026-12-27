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

extension PlanDecision {
    var isRevise: Bool { if case .revise = self { true } else { false } }
}
