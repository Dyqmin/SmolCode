import Foundation

/// The tags the TUI writes for a slash command the user typed (cli-facts.md, "Slash commands in the JSONL"):
/// `<command-name>/effort</command-name> <command-message>effort</command-message> <command-args>xhigh</command-args>`
/// (in either order), and for a command that runs locally, a separate line
/// `<local-command-stdout>…</local-command-stdout>` with what it printed.
public enum SlashCommandText {
    nonisolated(unsafe) private static let name = /<command-name>([^<]*)<\/command-name>/
    nonisolated(unsafe) private static let args = /<command-args>([\s\S]*?)<\/command-args>/
    nonisolated(unsafe) private static let tags = /\s*<command-(?:name|message|args)>[\s\S]*?<\/command-(?:name|message|args)>\s*/
    nonisolated(unsafe) private static let output = /^\s*<local-command-(stdout|stderr)>([\s\S]*)<\/local-command-\1>\s*$/

    /// The command as the user typed it ("/effort xhigh"), in place of its tags; other text stays after it.
    static func clean(_ text: String) -> String {
        guard text.contains("<command-name>"), let n = text.firstMatch(of: name) else { return text }
        var typed = String(n.1).trimmingCharacters(in: .whitespaces)
        if !typed.hasPrefix("/") { typed = "/" + typed }
        if let a = text.firstMatch(of: args) {
            let value = String(a.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { typed += " " + value }
        }
        let rest = text.replacing(tags, with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? typed : typed + "\n\n" + rest
    }

    /// What a local command printed, if the text is only that (nil otherwise). Empty output is "".
    public static func output(_ text: String) -> String? {
        guard text.hasPrefix("<local-command-") || text.drop(while: \.isWhitespace).hasPrefix("<local-command-"),
              let m = text.firstMatch(of: output) else { return nil }
        return ShellBlocks.stripANSI(String(m.2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
