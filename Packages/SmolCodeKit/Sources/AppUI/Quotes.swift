import AppCore
import Foundation
import ReadModel

/// Quote and Ask in Side Chat, from a reply's right-click menu (ADR 0110). The quote waits beside the field it
/// goes with and is sent in front of the message, in the desktop app's format (`PromptQuotes`).
extension AppModel {
    /// Quote: the selection waits in the composer and goes with the next message.
    func quote(_ text: String) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty, let id = selectedSessionID else { return }
        composerQuotes[id, default: []].append(text)
        composerFocusRequest += 1
    }

    func removeQuote(at index: Int) {
        guard let id = selectedSessionID, var list = composerQuotes[id], list.indices.contains(index) else { return }
        list.remove(at: index)
        composerQuotes[id] = list.isEmpty ? nil : list
    }

    /// The selected Session's quotes waiting in the composer.
    var pendingQuotes: [String] {
        selectedSessionID.flatMap { composerQuotes[$0] } ?? []
    }

    /// The prompt with the waiting quotes in front; they leave the composer.
    /// Also the code attached as context (ADR 0117), after the replies' quotes, each with its file and lines.
    func takingQuotes(into prompt: String) -> String {
        guard let id = selectedSessionID else { return prompt }
        let replies = (composerQuotes[id] ?? []).map { PromptQuotes.Quote(kind: .reply, text: $0) }
        let folder = selectedSessionFolder
        let excerpts = (composerExcerpts[id] ?? []).map { e in
            // A file outside the folder (the Session edited it, ADR 0145) is named by its absolute path already.
            let path = e.path.hasPrefix("/") ? e.path : folder.map { $0.appending(path: e.path).path } ?? e.path
            return PromptQuotes.Quote(kind: .attach, text: e.text,
                                      source: PromptQuotes.Location(path: path, line: e.line, lastLine: e.lastLine).source)
        }
        guard !replies.isEmpty || !excerpts.isEmpty else { return prompt }
        composerQuotes[id] = nil
        composerExcerpts[id] = nil
        return PromptQuotes.prompt(prompt, quotes: replies + excerpts)
    }

    /// Ask in Side Chat: a new side chat, with the selection waiting in its field for the question.
    func askInSideChat(_ text: String) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty, let parent = selectedSessionID else { return }
        newSideChat()
        sideChatQuotes[parent] = text
        sideChatFocusRequest += 1
    }

    /// Quote in the side chat panel: the selection waits in its field, for the next question there.
    func quoteInSideChat(_ text: String) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty, let parent = selectedSessionID else { return }
        sideChatQuotes[parent] = text
        sideChatFocusRequest += 1
    }

    var pendingSideChatQuote: String? {
        selectedSessionID.flatMap { sideChatQuotes[$0] }
    }

    func removeSideChatQuote() {
        guard let parent = selectedSessionID else { return }
        sideChatQuotes[parent] = nil
    }

    /// A side chat question with the waiting quote in front (`<!-- attach -->`); the quote leaves the field.
    func takingSideChatQuote(into question: String) -> String {
        guard let parent = selectedSessionID, let quote = sideChatQuotes[parent] else { return question }
        sideChatQuotes[parent] = nil
        return PromptQuotes.prompt(question, quoting: [quote], kind: .attach)
    }
}

/// A reply selection as quote text: the characters the reply's layout adds (zero-width spaces where inline code may
/// wrap, thin spaces around code, line separators) are dropped or made plain.
enum QuoteText {
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{2009}", with: "")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
