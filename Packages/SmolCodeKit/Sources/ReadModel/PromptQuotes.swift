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
/// question. It's plain prompt text: the model reads a comment and a blockquote. Parsing is lenient: anything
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
        public init(kind: Kind, text: String) { self.kind = kind; self.text = text }
    }

    public var quotes: [Quote]
    /// The message after the quotes.
    public var body: String

    public init(quotes: [Quote], body: String) { self.quotes = quotes; self.body = body }

    nonisolated(unsafe) private static let marker = /^<!-- (reply(?: \d+)?|attach) -->$/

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
            quotes.append(Quote(kind: m.1 == "attach" ? .attach : .reply, text: quoted.joined(separator: "\n")))
            while j < lines.count, lines[j].allSatisfy(\.isWhitespace) { j += 1 }
            i = j
        }
        guard !quotes.isEmpty else { return PromptQuotes(quotes: [], body: text) }
        return PromptQuotes(quotes: quotes, body: lines[i...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The prompt for `body` with `quotes` in front. Quotes in the Session are numbered, as the desktop app's
    /// "Add to prompt" writes them (`<!-- reply 1 -->`); a side chat's is `<!-- attach -->`.
    public static func prompt(_ body: String, quoting quotes: [String], kind: Kind) -> String {
        let quotes = quotes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !quotes.isEmpty else { return body }
        let blocks = quotes.enumerated().map { i, q in
            let marker = kind == .attach ? "<!-- attach -->" : "<!-- reply \(i + 1) -->"
            let lines = q.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }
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
