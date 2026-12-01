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

    static func relative(_ path: String, to cwd: URL?) -> String {
        guard let cwd else { return path }
        // /tmp, /var and /etc are symlinks into /private, and paths come in both forms; compare without it.
        func plain(_ p: String) -> String {
            for top in ["/private/tmp", "/private/var", "/private/etc"] where p == top || p.hasPrefix(top + "/") {
                return String(p.dropFirst("/private".count))
            }
            return p
        }
        let p = plain(path), base = plain(cwd.path).hasSuffix("/") ? plain(cwd.path) : plain(cwd.path) + "/"
        return p.hasPrefix(base) ? String(p.dropFirst(base.count)) : path
    }
}
