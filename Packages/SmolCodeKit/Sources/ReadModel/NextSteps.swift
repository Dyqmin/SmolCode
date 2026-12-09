import AppCore
import Foundation

/// What the agent leaves the user at the end of a turn (ADR 0143): the official desktop app's `wrap_up` call
/// (cli-facts, "Desktop app tool surface"). A recap, and when the next move is the user's, one question with
/// one or two answers to click.
public struct NextStep: Sendable, Equatable {
    public struct Answer: Sendable, Equatable {
        /// The button's text; a click sends it as the next prompt.
        public var label: String
        /// The desktop app's own action (`commit`, `create_pr`, …) the button stood for, if it was one.
        public var appAction: String?

        public init(label: String, appAction: String? = nil) {
            self.label = label
            self.appAction = appAction
        }
    }

    /// Two or three sentences: what changed and where it stands.
    public var recap: String
    /// The one decision the user is asked for.
    public var question: String?
    /// The agent's pick first.
    public var answers: [Answer]
    /// The work stops until the user answers.
    public var blocked: Bool

    public init(recap: String, question: String? = nil, answers: [Answer] = [], blocked: Bool = false) {
        self.recap = recap
        self.question = question
        self.answers = answers
        self.blocked = blocked
    }
}

/// A next step call's recap and whether the turn is blocked on the user (ADR 0144): what the sidebar needs.
public struct NextStepHead: Sendable, Equatable {
    public var recap: String?
    public var blocked: Bool
    public init(recap: String?, blocked: Bool) {
        self.recap = recap
        self.blocked = blocked
    }
}

public enum NextSteps {
    /// The tools that leave a next step. The desktop app's now; the app's own will join (ADR 0142).
    /// The desktop app's `wrap_up` and our own (ADR 0142), drawn the same way.
    public static let toolNames: Set<String> = ["mcp__ccd_turn__wrap_up", AppToolNames.wrapUp]

    public static func isNextStepTool(_ name: String?) -> Bool { name.map(toolNames.contains) ?? false }

    /// Labels for the desktop app's actions, which carry no label of their own. A click sends the label, so
    /// Claude does the work. `archive` and `new_session` act on the app, not the code: left out.
    static let appActionLabels: [String: String] = [
        "commit": "Commit",
        "create_pr": "Create PR",
        "merge": "Merge",
        "fix_ci": "Fix CI",
        "address_comments": "Address comments",
        "resolve_conflicts": "Resolve conflicts",
        "verify": "Verify",
    ]

    /// The card a call draws, or nil when it draws none, like the desktop app: a call with only a recap (the
    /// recap is then the Session's status), one the app refused (its result starts "Not shown", and the agent
    /// calls again), or one that failed.
    public static func card(input: JSONValue, result: ToolResult?) -> NextStep? {
        if let result, result.isError || result.text.hasPrefix("Not shown") { return nil }
        let question = trimmed(input["ask"]?.stringValue)
        // The desktop app's `actions` ({label} or {action}), or our own `answers` (plain labels, ADR 0142).
        let answers: [NextStep.Answer] = (input["actions"]?.arrayValue ?? []).compactMap { item in
            if let action = item["action"]?.stringValue {
                return appActionLabels[action].map { NextStep.Answer(label: $0, appAction: action) }
            }
            return trimmed(item["label"]?.stringValue).map { NextStep.Answer(label: $0) }
        } + (input["answers"]?.arrayValue ?? []).compactMap { trimmed($0.stringValue).map { NextStep.Answer(label: $0) } }
        guard question != nil || !answers.isEmpty else { return nil }
        return NextStep(recap: trimmed(input["recap"]?.stringValue) ?? "", question: question, answers: answers,
                        blocked: input["blocked"]?.boolValue ?? false)
    }

    /// What the Session index keeps of a next step call (ADR 0144): read without its result, so a call the app
    /// refused counts until the agent's retry replaces it.
    public static func head(input: JSONValue) -> NextStepHead {
        NextStepHead(recap: trimmed(input["recap"]?.stringValue), blocked: input["blocked"]?.boolValue ?? false)
    }

    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
