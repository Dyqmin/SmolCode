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

    /// The reverse of `serialize`, for restoring a prompt from history: `/name args` → (name, args). Nil
    /// when the prompt doesn't start with a command name (a path like `/Users/…` has a second slash).
    static func split(_ prompt: String) -> (name: String, args: String)? {
        guard prompt.hasPrefix("/") else { return nil }
        let rest = prompt.dropFirst()
        let name = rest.prefix { !$0.isWhitespace }
        guard !name.isEmpty, !name.contains("/") else { return nil }
        return (String(name), rest.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The message sent for a Chip: `/name args`.
    static func serialize(name: String, args: String) -> String {
        let a = args.trimmingCharacters(in: .whitespacesAndNewlines)
        return "/" + name + (a.isEmpty ? "" : " " + a)
    }
}
