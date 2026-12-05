import AppCore
import Foundation

/// A comment on a line of a file in the Files panel (ADR 0114), waiting in the composer for the next message.
struct CodeComment: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Relative to the Session's folder, as the Files panel shows it.
    var path: String
    /// 1-based.
    var line: Int
    /// The line's text as it is in the file.
    var code: String
    var text: String
}

/// The desktop app's prompt text for code comments (cli-facts, "Code comments in prompts").
enum CodeCommentText {
    /// Each comment as "In `path` at line N:", the line in a fenced block, then the comment; blocks separated by a
    /// blank line, the message (if any) after them.
    static func prompt(_ message: String, commenting comments: [CodeComment]) -> String {
        guard !comments.isEmpty else { return message }
        let blocks = comments.map { c in
            "In `\(c.path)` at line \(c.line):\n```\(fence(for: c.path))\n\(c.code)\n```\n\(c.text)"
        }
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return (blocks + (message.isEmpty ? [] : [message])).joined(separator: "\n\n")
    }

    /// The fence tag for a file: Markdown's usual names by extension (`python` for `.py`, as the desktop app
    /// wrote), else the extension itself.
    static func fence(for path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        return fences[ext] ?? ext
    }

    private static let fences = [
        "py": "python", "ts": "typescript", "tsx": "tsx", "js": "javascript", "mjs": "javascript", "cjs": "javascript",
        "jsx": "jsx", "rb": "ruby", "rs": "rust", "sh": "bash", "zsh": "bash", "md": "markdown", "yml": "yaml",
        "kt": "kotlin", "cs": "csharp", "h": "c", "hpp": "cpp", "cc": "cpp", "m": "objectivec", "htm": "html",
    ]

    /// The text of line `line` (1-based) of `text`, without its line break; nil past the end.
    static func line(_ line: Int, of text: String) -> String? {
        guard line >= 1 else { return nil }
        var current = 1
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "\n" || text[i] == "\r\n" {
                if current == line { return String(text[start..<i]).trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
                current += 1
                start = text.index(after: i)
            }
            i = text.index(after: i)
        }
        return current == line ? String(text[start...]) : nil
    }
}

extension AppModel {
    /// The selected Session's comments waiting in the composer.
    var pendingComments: [CodeComment] {
        selectedSessionID.flatMap { composerComments[$0] } ?? []
    }

    /// Adds a comment on `line` of `path` (the line's text is `code`); empty text adds nothing.
    func addComment(path: String, line: Int, code: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let id = selectedSessionID else { return }
        composerComments[id, default: []].append(CodeComment(path: path, line: line, code: code, text: text))
    }

    func editComment(_ comment: CodeComment.ID, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = selectedSessionID, let i = composerComments[id]?.firstIndex(where: { $0.id == comment }) else { return }
        if text.isEmpty { removeComment(comment) } else { composerComments[id]?[i].text = text }
    }

    func removeComment(_ comment: CodeComment.ID) {
        guard let id = selectedSessionID, var list = composerComments[id] else { return }
        list.removeAll { $0.id == comment }
        composerComments[id] = list.isEmpty ? nil : list
    }

    /// Opens the Files panel on `path` and scrolls to `line` (a comment's chip).
    func showFile(_ path: String, line: Int) {
        filesPanelOpen = true
        files.show(path, line: line)
    }

    /// The message with the waiting comments in front; they leave the composer.
    func takingComments(into message: String) -> String {
        guard let id = selectedSessionID, let list = composerComments[id], !list.isEmpty else { return message }
        composerComments[id] = nil
        return CodeCommentText.prompt(message, commenting: list)
    }
}
