import AppCore
import Foundation

/// A comment on text selected in a proposed plan (ADR 0072).
struct PlanComment: Identifiable, Equatable, Sendable {
    var id = UUID()
    var quote: String
    var text: String
    /// Where the quote sits in the rendered plan (UTF-16), for marking it.
    var range: NSRange
}

/// The desktop app's text format for plan comments (seen in desktop transcripts, cli-facts).
enum ReviewText {
    /// The `ExitPlanMode` deny message for "Revise": each comment on its quoted selection, then the note.
    static func revision(_ comments: [PlanComment], note: String) -> String {
        let blocks = comments.map { c in
            let quoted = c.quote.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
            return "On selected text:\n\(quoted)\n\(c.text)"
        }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return (blocks + (note.isEmpty ? [] : [note])).joined(separator: "\n\n")
    }
}
