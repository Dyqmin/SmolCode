import AppCore
import Foundation
import Runners

/// The comments on a proposed plan, until it's answered (ADR 0072).
struct PlanReview: Equatable, Sendable {
    var plan: ProposedPlan
    var comments: [PlanComment] = []
}

extension ProposedPlan {
    /// The plan's first heading, else its first line.
    var title: String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { $0.hasPrefix("#") } ?? lines.first { !$0.isEmpty } ?? "Plan"
        // Plain text: the card shows it as a title, so Markdown marks go.
        return line.drop { $0 == "#" }.filter { !"`*_".contains($0) }.trimmingCharacters(in: .whitespaces)
    }
}

/// How a proposed plan can be accepted here.
struct PlanChoices: Equatable {
    /// What plain accepting does.
    var acceptSummary: String
    /// The modes it can be accepted into instead, the suggested one first.
    var modes: [SessionMode]
}

extension SessionMode {
    /// Accepting a plan into this mode, on its button.
    var acceptTitle: String {
        switch self {
        case .acceptEdits: "Accept and allow edits"
        case .auto, .manual, .plan, .bypass: "Accept and use \(name.lowercased()) mode"
        }
    }
}
