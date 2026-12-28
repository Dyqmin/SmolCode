import CommandSystem
import Observation

/// What's typed in the composer. In the model, not the view, since two views show it: the Session's composer and, over
/// a maximized Files or Changes tab, the floating one (ADR 0200).
@MainActor @Observable
final class ComposerDraft {
    var text = ""
    /// The accepted command, shown as a Chip left of the text view (commands.md, "The Chip").
    var chip: CommandEntry?
    /// `!` typed at the start: Return runs the text as a shell command (ADR 0068).
    var shellMode = false
    /// ↑ in shell mode walks back through earlier commands (ADR 0068): how far back, nil when not browsing.
    @ObservationIgnored var shellHistoryIndex: Int?
    /// Set while history fills the field, so that change doesn't end browsing.
    @ObservationIgnored var fillingFromHistory = false
    var pickerDismissed = false
    /// The floating composer is open: it, not the covered one, follows what's typed.
    var floatingOpen = false

    /// Adds to what's typed (dictation, a mention), a space between.
    func add(_ more: String) {
        text += (text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + more
    }

    /// What's typed, on one line; nil when there's nothing.
    var summary: String? {
        let typed = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let parts = [chip.map { "/" + $0.name } ?? (shellMode ? "!" : nil), typed.isEmpty ? nil : typed].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
