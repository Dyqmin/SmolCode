import CommandSystem
import Foundation

/// When the `/` Picker is open, and what it filters on (commands.md, "`/` in the composer"):
/// - only for `/` at the very start of the message;
/// - closed (literal text kept) on a second `/` (a pasted path like `/Users/…`), on whitespace before a choice,
///   or after Esc until the text stops starting with `/`;
/// - nothing matching also closes it (decided by the caller from the ranked rows).
enum SlashCommandRules {
    static func query(for text: String, dismissed: Bool) -> String? {
        guard !dismissed, text.hasPrefix("/") else { return nil }
        let rest = text.dropFirst()
        if rest.contains("/") || rest.contains(where: \.isWhitespace) { return nil }
        return String(rest)
    }

    /// Whether an Esc dismissal still applies to `text`.
    static func dismissalStillApplies(to text: String) -> Bool { text.hasPrefix("/") }

    /// The command a message starts with (`/name args`, or its harness's spelling) and its arguments, when it's one of `commands`.
    @MainActor static func split(_ message: String, _ commands: CommandRegistry) -> (entry: CommandEntry, args: String)? {
        let word = message.prefix { !$0.isWhitespace }
        guard let entry = commands.entry(invokedBy: String(word)) else { return nil }
        return (entry, message.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A command as a message: its first word, then the arguments.
    static func serialize(_ word: String, args: String) -> String {
        let a = args.trimmingCharacters(in: .whitespacesAndNewlines)
        return word + (a.isEmpty ? "" : " " + a)
    }
}
