import Foundation
import ReadModel

/// A comment on a line, or lines, of a file in the Files panel (ADRs 0114, 0116), waiting in the composer for the
/// next message.
struct CodeComment: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Relative to the Session's folder, as the Files panel shows it.
    var path: String
    /// The first line, 1-based.
    var line: Int
    /// The last line; `line` for a comment on one line.
    var lastLine: Int
    /// The lines' text as it is in the file.
    var code: String
    var text: String
}

/// The desktop app's prompt text for code comments (cli-facts, "Code comments in prompts").
enum CodeCommentText {
    /// Each comment as "In `path` at line N:", the line in a fenced block, then the note; the message (if any)
    /// after them (`PromptComments`, which also reads them back).
    static func prompt(_ message: String, commenting comments: [CodeComment]) -> String {
        PromptComments.prompt(message, commenting: comments.map {
            PromptComments.Comment(path: $0.path, line: $0.line, lastLine: $0.lastLine, language: fence(for: $0.path), code: $0.code, text: $0.text)
        })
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

    /// Lines `lines` (1-based) of `text`, joined by line breaks; nil when they start past the end.
    static func lines(_ lines: ClosedRange<Int>, of text: String) -> String? {
        var out: [String] = []
        for n in lines {
            guard let line = line(n, of: text) else { break }
            out.append(line)
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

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

/// Code attached as context from the Files panel (ADR 0117): the selected text, sent as an Excerpt with its
/// file and lines (`<!-- attach: /abs/path:L17 -->`).
struct CodeExcerpt: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Relative to the Session's folder.
    var path: String
    var line: Int
    var lastLine: Int
    var text: String
}

/// How a comment's lines are named in the UI: "14" or "16–18".
enum CommentLines {
    static func short(_ line: Int, _ last: Int) -> String { last > line ? "\(line)–\(last)" : "\(line)" }

    /// "Line 14" or "Lines 16–18".
    static func label(_ line: Int, _ last: Int) -> String { (last > line ? "Lines " : "Line ") + short(line, last) }
}
