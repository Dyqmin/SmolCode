import AppCore
import Foundation

/// The texts nested Sessions leave in transcripts (ADR 0205): the brief a child starts with, and the notes its parent
/// gets. Both are ordinary user lines in the JSONL, recognised here by their form.
public enum NestedSessions {
    /// Whether a tool call is drawn as a nested Session's card or row.
    public static func isStartTool(_ name: String?) -> Bool { name == AppToolNames.startSession }

    static let noteOpen = "<nested-sessions-event>"
    static let noteClose = "</nested-sessions-event>"

    /// A turn the app started to give Claude its nested Sessions' reports: from the app, not the user.
    public static func isNote(_ text: String) -> Bool { text.hasPrefix(noteOpen) }

    /// The message of such a turn. `summary` is what its row says.
    public static func note(summary: String, body: String) -> String {
        "\(noteOpen)\n<summary>\(neutral(summary))</summary>\n\(neutral(body))\n\(noteClose)"
    }

    /// The summary of a note with reports under these titles, one per report: a Session can report twice in one note.
    public static func summary(_ titles: [String]) -> String {
        let sessions = Set(titles).count
        if sessions > 1 { return "Messages from \(sessions) nested Sessions" }
        return (titles.count > 1 ? "\(titles.count) messages" : "Message") + " from nested Session \(titles.first ?? "")"
    }

    /// What a note says, without the tags around it, for its opened row. Other text is returned as it is.
    public static func body(_ text: String) -> String {
        guard isNote(text) else { return text }
        var body = Substring(text)
        if let end = body.range(of: "</summary>") { body = body[end.upperBound...] } else { body = body.dropFirst(noteOpen.count) }
        if let close = body.range(of: noteClose, options: .backwards) { body = body[..<close.lowerBound] }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A note put in front of the user's own message: a system reminder, so it never shows as their text.
    public static func reminder(_ body: String) -> String {
        "\(SystemReminders.open)\n\(neutral(body))\n\(SystemReminders.close)\n\n"
    }

    /// A child's words can't close the block they're quoted in.
    public static func neutral(_ text: String) -> String {
        text.replacingOccurrences(of: SystemReminders.close, with: "</system_reminder>")
            .replacingOccurrences(of: noteClose, with: "</nested_sessions_event>")
    }
}

/// A child's first prompt: what it needs to know, then its task. The desktop app's format, so its children read the
/// same (cli-facts, "`ccd_session` `start_session` in detail").
public struct NestedBrief: Equatable, Sendable {
    public var background: String
    public var task: String

    public init(background: String, task: String) {
        self.background = background
        self.task = task
    }

    static let opening = "Background (from the session that started this one):"
    static let divider = "\n\nTask:"

    public var text: String { "\(Self.opening)\n\(background)\(Self.divider)\n\(task)" }

    /// Nil when the text isn't a brief. The task starts at the first divider: the background is
    /// written without one.
    public init?(_ text: String) {
        guard text.hasPrefix(Self.opening), let split = text.range(of: Self.divider) else { return nil }
        background = text[text.index(text.startIndex, offsetBy: Self.opening.count)..<split.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        task = text[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return nil }
    }
}

/// A follow-up a nested Session gets from the one that started it (ADR 0206). Written by Claude, so its row says so.
public struct NestedMessage: Equatable, Sendable {
    public var from: String
    public var body: String

    public init(from: String, body: String) {
        self.from = from
        self.body = body
    }

    static let opening = "Message (from the session that started this one, \u{201C}"
    static let divider = "\u{201D}):\n"

    public var text: String {
        "\(Self.opening)\(from.replacingOccurrences(of: "\n", with: " "))\(Self.divider)\(body)"
    }

    /// Nil when the text isn't such a message.
    public init?(_ text: String) {
        guard text.hasPrefix(Self.opening), let split = text.range(of: Self.divider) else { return nil }
        from = String(text[text.index(text.startIndex, offsetBy: Self.opening.count)..<split.lowerBound])
        body = text[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.contains("\n"), !body.isEmpty else { return nil }
    }
}
