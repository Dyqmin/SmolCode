import Foundation

/// Comments on lines of files at the start of a prompt, in the desktop app's format (cli-facts.md, "Code comments
/// in prompts"; ADR 0114): per comment a header, the line in a fenced block, the note; a blank line between them
/// and before the message.
///
///     In `tools/collect_assets.py` at line 14:
///     ```python
///     import sys
///     ```
///     Hmm very interesting
///
///     the message
///
/// A range of lines is "at lines 16-18", the block holding all of them.
///
/// Plain prompt text: the model reads Markdown. A note ends at the first blank line (the app writes notes without
/// blank lines). Parsing is lenient: anything that doesn't match exactly is left as the prompt's text.
public struct PromptComments: Equatable, Sendable {
    public struct Comment: Equatable, Sendable {
        /// Relative to the Session's folder.
        public var path: String
        /// The first line, 1-based.
        public var line: Int
        /// The last line; `line` for a comment on one line.
        public var lastLine: Int
        /// The fence's tag (`python`), empty when it has none.
        public var language: String
        /// The commented code, as in the file.
        public var code: String
        public var text: String

        public init(path: String, line: Int, lastLine: Int? = nil, language: String, code: String, text: String) {
            self.path = path
            self.line = line
            self.lastLine = max(line, lastLine ?? line)
            self.language = language
            self.code = code
            self.text = text
        }
    }

    public var comments: [Comment]
    /// The message after the comments.
    public var body: String

    public init(comments: [Comment], body: String) { self.comments = comments; self.body = body }

    /// One line ("at line 14") or a range, as the desktop app writes it ("at lines 16-18").
    nonisolated(unsafe) private static let header = /^In `([^`\n]+)` at (?:line (\d+)|lines (\d+)-(\d+)):$/
    nonisolated(unsafe) private static let fence = /^```([\w+#.-]*)$/

    /// The comments at the start of `text` and the message after them; none when it doesn't start with one.
    public static func parse(_ text: String) -> PromptComments {
        guard text.hasPrefix("In `") else { return PromptComments(comments: [], body: text) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var comments: [Comment] = []
        var i = 0
        while i < lines.count, let h = lines[i].wholeMatch(of: header), let line = Int(h.2 ?? h.3 ?? ""),
              i + 1 < lines.count, let f = lines[i + 1].wholeMatch(of: fence) {
            var j = i + 2
            var code: [Substring] = []
            while j < lines.count, lines[j] != "```" {
                code.append(lines[j])
                j += 1
            }
            guard j < lines.count else { break }  // no closing fence: not ours
            j += 1
            var note: [Substring] = []
            while j < lines.count, !lines[j].allSatisfy(\.isWhitespace) {
                note.append(lines[j])
                j += 1
            }
            guard !note.isEmpty else { break }
            comments.append(Comment(path: String(h.1), line: line, lastLine: h.4.flatMap { Int($0) }, language: String(f.1),
                                    code: code.joined(separator: "\n"), text: note.joined(separator: "\n")))
            while j < lines.count, lines[j].allSatisfy(\.isWhitespace) { j += 1 }
            i = j
        }
        guard !comments.isEmpty else { return PromptComments(comments: [], body: text) }
        return PromptComments(comments: comments,
                              body: lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The prompt for `body` with `comments` in front; their notes lose blank lines (a note ends at one).
    public static func prompt(_ body: String, commenting comments: [Comment]) -> String {
        guard !comments.isEmpty else { return body }
        let blocks = comments.map { c in
            "In `\(c.path)` at \(c.lastLine > c.line ? "lines \(c.line)-\(c.lastLine)" : "line \(c.line)"):\n```\(c.language)\n\(c.code)\n```\n\(note(c.text))"
        }
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return (blocks + (body.isEmpty ? [] : [body])).joined(separator: "\n\n")
    }

    /// A note as written: trimmed, without blank lines.
    public static func note(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message without its comments, for titles, search and prompt history; the notes when the prompt is only
    /// comments.
    public static func body(of text: String) -> String {
        let parsed = parse(text)
        guard !parsed.comments.isEmpty else { return text }
        return parsed.body.isEmpty ? parsed.comments.map(\.text).joined(separator: "\n") : parsed.body
    }
}
