import Foundation

/// Text quoted from a reply at the start of a prompt, in the desktop app's format (cli-facts.md, "Quotes";
/// ADR 0110): a marker comment, the quote as `> ` lines, a blank line, then the message.
///
///     <!-- reply 1 -->
///     > Doing well, thanks
///
///     this is my message
///
/// `reply` (optionally numbered) is a Quote in the Session; `attach` is a quote sent with a side chat's
/// question, or, with a source (`<!-- attach: /abs/path/file.py:L17 -->`), code attached as context from a file
/// (ADR 0117). It's plain prompt text: the model reads a comment and a blockquote. Parsing is lenient: anything
/// that doesn't match exactly is left as the prompt's text.
public struct PromptQuotes: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `<!-- reply -->` or `<!-- reply N -->`: Quote, in the Session.
        case reply
        /// `<!-- attach -->`: a quote sent with a side chat's question (the desktop app's "Excerpt").
        case attach
    }

    public struct Quote: Equatable, Sendable {
        public var kind: Kind
        public var text: String
        /// Where an `attach` quote came from, as written after `attach: ` (`/abs/path:L17`); nil without one.
        public var source: String?
        public init(kind: Kind, text: String, source: String? = nil) {
            self.kind = kind
            self.text = text
            self.source = source
        }
    }

    /// A source's file and lines: `/abs/path:L17`, or a range `:L16-L18` (also read: `:L16-18`).
    public struct Location: Equatable, Sendable {
        public var path: String
        public var line: Int
        public var lastLine: Int
        public init(path: String, line: Int, lastLine: Int? = nil) {
            self.path = path
            self.line = line
            self.lastLine = max(line, lastLine ?? line)
        }

        nonisolated(unsafe) private static let pattern = /^(.+):L(\d+)(?:-L?(\d+))?$/

        public init?(_ source: String) {
            guard let m = source.wholeMatch(of: Self.pattern), let line = Int(m.2) else { return nil }
            self.init(path: String(m.1), line: line, lastLine: m.3.flatMap { Int($0) })
        }

        public var source: String { path + ":L\(line)" + (lastLine > line ? "-L\(lastLine)" : "") }
    }

    public var quotes: [Quote]
    /// The message after the quotes.
    public var body: String

    public init(quotes: [Quote], body: String) { self.quotes = quotes; self.body = body }

    nonisolated(unsafe) private static let marker = /^<!-- (reply(?: \d+)?|attach(?:: ([^\n]+?))?) -->$/

    /// The quotes at the start of `text` and the message after them; no quotes when it doesn't start with one.
    public static func parse(_ text: String) -> PromptQuotes {
        guard text.hasPrefix("<!-- ") else { return PromptQuotes(quotes: [], body: text) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var quotes: [Quote] = []
        var i = 0
        while i < lines.count, let m = lines[i].wholeMatch(of: marker) {
            var j = i + 1
            var quoted: [Substring] = []
            while j < lines.count, lines[j].hasPrefix(">") {
                let line = lines[j].dropFirst()
                quoted.append(line.hasPrefix(" ") ? line.dropFirst() : line)
                j += 1
            }
            guard !quoted.isEmpty else { break }  // a marker without a quote: not ours, leave it as text
            quotes.append(Quote(kind: m.1.hasPrefix("attach") ? .attach : .reply, text: quoted.joined(separator: "\n"),
                                source: m.2.map(String.init)))
            while j < lines.count, lines[j].allSatisfy(\.isWhitespace) { j += 1 }
            i = j
        }
        guard !quotes.isEmpty else { return PromptQuotes(quotes: [], body: text) }
        return PromptQuotes(quotes: quotes, body: lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The prompt for `body` with `quotes` in front. Quotes in the Session are numbered, as the desktop app's
    /// "Add to prompt" writes them (`<!-- reply 1 -->`); a side chat's is `<!-- attach -->`.
    public static func prompt(_ body: String, quoting quotes: [String], kind: Kind) -> String {
        prompt(body, quotes: quotes.map { Quote(kind: kind, text: $0) })
    }

    /// The prompt for `body` with `quotes` in front, each with its marker: replies numbered in order, `attach`
    /// with its source when it has one.
    public static func prompt(_ body: String, quotes: [Quote]) -> String {
        let quotes = quotes.map { q in
            var q = q
            q.text = q.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return q
        }.filter { !$0.text.isEmpty }
        guard !quotes.isEmpty else { return body }
        var replies = 0
        let blocks = quotes.map { q in
            let marker: String
            switch q.kind {
            case .attach: marker = q.source.map { "<!-- attach: \($0) -->" } ?? "<!-- attach -->"
            case .reply:
                replies += 1
                marker = "<!-- reply \(replies) -->"
            }
            let lines = q.text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }
            return ([marker] + lines).joined(separator: "\n")
        }
        return (blocks + [body]).joined(separator: "\n\n")
    }

    /// The message without its quotes, for titles, search and prompt history; the text itself when the prompt is
    /// only a quote.
    public static func body(of text: String) -> String {
        let parsed = parse(text)
        return parsed.quotes.isEmpty || parsed.body.isEmpty ? text : parsed.body
    }
}
