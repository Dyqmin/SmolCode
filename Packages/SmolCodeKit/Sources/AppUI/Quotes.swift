import Foundation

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
