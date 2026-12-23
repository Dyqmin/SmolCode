import AppKit
import AppCore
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

extension AppModel {
    /// The selected Session's comments waiting in the composer.
    var pendingComments: [CodeComment] {
        selectedSessionID.flatMap { composerComments[$0] } ?? []
    }

    /// Adds a comment on `lines` of `path` (their text is `code`); empty text adds nothing.
    func addComment(path: String, lines: ClosedRange<Int>, code: String, text: String) {
        let text = PromptComments.note(text)
        guard !text.isEmpty, let id = selectedSessionID else { return }
        composerComments[id, default: []].append(CodeComment(path: path, line: lines.lowerBound, lastLine: lines.upperBound,
                                                                 code: code, text: text))
    }

    func editComment(_ comment: CodeComment.ID, text: String) {
        let text = PromptComments.note(text)
        guard let id = selectedSessionID, let i = composerComments[id]?.firstIndex(where: { $0.id == comment }) else { return }
        if text.isEmpty { removeComment(comment) } else { composerComments[id]?[i].text = text }
    }

    func removeComment(_ comment: CodeComment.ID) {
        guard let id = selectedSessionID, var list = composerComments[id] else { return }
        list.removeAll { $0.id == comment }
        composerComments[id] = list.isEmpty ? nil : list
    }

    /// Opens `path` in the Files tab and scrolls to `line`, if given.
    func showFile(_ path: String, line: Int? = nil) {
        showFilesPanel()
        if let line { files.show(path, line: line) } else { files.show(path) }
    }

    /// Shows a line that a comment or attached code is about: in its diff when Changes is showing that file, else in Files.
    func showCode(_ path: String, line: Int) {
        if changesPanelOpen, changedFiles.selected?.path == path { changedFiles.show(path, line: line) } else { showFile(path, line: line) }
    }

    /// The message with the waiting comments in front; they leave the composer.
    func takingComments(into message: String) -> String {
        guard let id = selectedSessionID, let list = composerComments[id], !list.isEmpty else { return message }
        composerComments[id] = nil
        return CodeCommentText.prompt(message, commenting: list)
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

extension AppModel {
    var pendingExcerpts: [CodeExcerpt] {
        selectedSessionID.flatMap { composerExcerpts[$0] } ?? []
    }

    /// Attach as Context: the selection waits in the composer and goes with the next message.
    func attachExcerpt(path: String, lines: ClosedRange<Int>, text: String) {
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, let id = selectedSessionID else { return }
        composerExcerpts[id, default: []].append(CodeExcerpt(path: path, line: lines.lowerBound, lastLine: lines.upperBound, text: text))
        composerFocusRequest += 1
    }

    /// Attach as Context on a file in the tree (ADR 0141): an `@path` mention goes in the composer, the desktop
    /// app's format, shown there as a token.
    func attachFile(_ path: String) {
        guard selectedSessionID != nil else { return }
        composerInsert = "@" + path + " "
        composerFocusRequest += 1
    }

    func removeExcerpt(_ excerpt: CodeExcerpt.ID) {
        guard let id = selectedSessionID, var list = composerExcerpts[id] else { return }
        list.removeAll { $0.id == excerpt }
        composerExcerpts[id] = list.isEmpty ? nil : list
    }
}

/// How a comment's lines are named in the UI: "14" or "16–18".
enum CommentLines {
    static func short(_ line: Int, _ last: Int) -> String { last > line ? "\(line)–\(last)" : "\(line)" }

    /// "Line 14" or "Lines 16–18".
    static func label(_ line: Int, _ last: Int) -> String { (last > line ? "Lines " : "Line ") + short(line, last) }
}
