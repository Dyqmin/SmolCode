import AppCore
import Foundation
import Highlighting

/// A comment on one line of the diff view, waiting to go with the next message (ADR 0071).
struct DiffComment: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Absolute path of the changed file.
    var path: String
    /// The line's number in the file now, when known.
    var line: Int?
    var lineText: String
    var text: String
    /// The diff row it hangs under (`DiffRow.lineID`).
    var anchor: String
}

/// A comment on text selected in a proposed plan (ADR 0072).
struct PlanComment: Identifiable, Equatable, Sendable {
    var id = UUID()
    var quote: String
    var text: String
    /// Where the quote sits in the rendered plan (UTF-16), for marking it.
    var range: NSRange
}

/// The desktop app's text formats for both kinds of comments (seen in desktop transcripts, cli-facts).
enum ReviewText {
    /// The prompt with the diff comments in front: one block per comment, then the typed text.
    static func prompt(_ text: String, comments: [DiffComment], cwd: URL?) -> String {
        guard !comments.isEmpty else { return text }
        let blocks = comments.map { c in
            let header = c.line.map { "In `\(relative(c.path, to: cwd))` at line \($0):" } ?? "In `\(relative(c.path, to: cwd))`:"
            return "\(header)\n```\(fenceTag(c.path))\n\(c.lineText)\n```\n\(c.text)"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return blocks.joined(separator: "\n\n") + (trimmed.isEmpty ? "" : "\n\n\n" + trimmed)
    }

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

    /// The code fence tag for a file, from its extension.
    static func fenceTag(_ path: String) -> String {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if let language = CodeLanguage(fenceTag: ext) { return language.rawValue }
        let names = ["rb": "ruby", "rs": "rust", "go": "go", "kt": "kotlin", "md": "markdown", "yml": "yaml",
                     "sh": "bash", "zsh": "bash", "h": "c", "m": "objective-c", "cs": "csharp", "cpp": "cpp"]
        return names[ext] ?? ext
    }
}

// MARK: Diff comments in the app

extension AppModel {
    /// The selected Session's diff comments, in the order they were added.
    var pendingDiffComments: [DiffComment] {
        selectedSessionID.map { diffComments[$0] ?? [] } ?? []
    }

    func addDiffComment(_ comment: DiffComment) {
        guard let id = selectedSessionID else { return }
        motion.animate { diffComments[id, default: []].append(comment) }
    }

    func removeDiffComment(_ commentID: UUID) {
        motion.animate {
            for (session, list) in diffComments { diffComments[session] = list.filter { $0.id != commentID } }
        }
    }

    /// The prompt with the diff comments in front; they leave the pending list.
    func takingDiffComments(into prompt: String) -> String {
        guard let id = selectedSessionID, let list = diffComments[id], !list.isEmpty else { return prompt }
        diffComments[id] = nil
        return ReviewText.prompt(prompt, comments: list, cwd: selectedSessionFolder)
    }
}
