import Foundation

/// What the CLI writes when the user stops a turn (cli-facts, "Interrupt"), reduced to what the transcript shows:
/// a quiet "Stopped", not the CLI's text to the model, and not a message the user typed.
public enum Interruption {
    /// The CLI's own user line after an interrupt: `[Request interrupted by user]`, or `… for tool use]` when a
    /// tool was running (`rowSource: "harness"`). Not a prompt.
    public static func isMarker(_ text: String) -> Bool {
        text.hasPrefix("[Request interrupted by user") && text.hasSuffix("]") && text.count < 80
    }

    /// How a tool call ended without running to completion.
    public enum ToolStop: Sendable, Equatable {
        /// Stopped while running (an interrupt): it may have run in part.
        case stopped
        /// Refused before it ran; `note` is what the user said, if anything (the desktop app's plan comments).
        case declined(note: String?)
        /// Turned down by auto mode's classifier before it ran (cli-facts, "Auto mode denials"); `reason` is its
        /// category ("Unauthorized Access").
        case blocked(reason: String?)
    }

    static let blockedPrefix = "Permission for this action was denied by the Claude Code auto mode classifier."

    static let rejectionPrefix = "The user doesn't want to proceed with this tool use."

    /// A result `toolStop` reads as stopped, for a harness that only marks the call.
    static let stoppedResult = rejectionPrefix + " It was stopped while running."

    /// Reads a tool result the CLI wrote for a call the user stopped or refused. Nil for any other result.
    public static func toolStop(_ result: String) -> ToolStop? {
        if result.hasPrefix(blockedPrefix) || result.hasPrefix("Error: " + blockedPrefix) {
            let reason = result.firstMatch(of: /Reason: \[([^\]]+)\]/).map { String($0.1) }
            return .blocked(reason: reason)
        }
        guard result.hasPrefix(rejectionPrefix) else { return nil }
        if result.contains("stopped while running") { return .stopped }
        let note = result.range(of: "the user said:").map {
            String(result[$0.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return .declined(note: note?.isEmpty == false ? note : nil)
    }
}
