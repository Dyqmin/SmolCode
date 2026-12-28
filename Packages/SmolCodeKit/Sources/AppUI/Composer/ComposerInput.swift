import AppKit
import CommandSystem
import Observation

/// What the keys and the typing do in one composer: the `/` Picker, prompt history (⌃R), shell mode with its history, and the
/// Chip. Two composers can show the one `ComposerDraft` (ADR 0200), each with an input of its own; only the one in use gets
/// `textChanged`. What reaches past the composer (sending, stopping the turn, closing) is handed back as an `Outcome`.
@MainActor @Observable
final class ComposerInput {
    /// What it's given: the draft, and what the Pickers list.
    struct Needs {
        let draft: ComposerDraft
        /// The Session's commands; nil without a Session.
        var commands: () -> CommandRegistry?
        var commandRows: (CommandRegistry) -> [PickerEntry]
        var recency: () -> [String: Date]
        /// Earlier prompts matching a query, in this project or all.
        var prompts: (_ query: String, _ allProjects: Bool) -> @Sendable () async -> [PickerEntry]
        var hasProject: () -> Bool
        /// Commands run in shell mode, newest last.
        var shellHistory: () -> [String]
        var animate: (() -> Void) -> Void
    }

    /// What's left to do about a key.
    enum Outcome: Equatable {
        case handled
        /// The text view's own.
        case unhandled
        case submit
        case cycleMode
        /// Esc with nothing of the composer's to close.
        case leave
    }

    private(set) var picker: PickerModel?
    /// Prompt history: its own Picker with a search field, above the composer.
    private(set) var history: PickerModel?
    var historyAll = false
    /// Bumped to give the keyboard back to the text field, e.g. when prompt history closes: its search field
    /// had the keyboard, and removing it leaves the window with no focused field.
    private(set) var focusRequest = 0
    @ObservationIgnored private var needs: Needs?

    func focus() { focusRequest += 1 }

    /// Once, when the composer appears.
    func start(_ needs: Needs) {
        guard self.needs == nil else { return }
        self.needs = needs
        picker = PickerModel(placeholder: "Commands", source: { needs.commands().map(needs.commandRows) ?? [] },
                             recency: { needs.recency() }) { [weak self] entry in self?.accept(entry.id) }
        if let q = SlashCommandRules.query(for: needs.draft.text, dismissed: needs.draft.pickerDismissed) { picker?.query = q }
    }

    // MARK: Typing

    func textChanged(_ new: String) {
        guard let needs else { return }
        let draft = needs.draft
        if draft.fillingFromHistory { draft.fillingFromHistory = false } else { draft.shellHistoryIndex = nil }
        if !draft.shellMode, draft.chip == nil, new.hasPrefix("!") {
            needs.animate { draft.shellMode = true }
            draft.text = String(new.dropFirst())
            return
        }
        if draft.pickerDismissed, !SlashCommandRules.dismissalStillApplies(to: new) { draft.pickerDismissed = false }
        if let q = SlashCommandRules.query(for: new, dismissed: draft.pickerDismissed) {
            picker?.refresh()
            picker?.query = q
        }
    }

    // MARK: Keys

    /// Layered keys: with the Picker open, arrows move, Return/Tab accept, Esc closes it. Otherwise Return
    /// sends, Esc interrupts, and Backspace in an empty field turns the Chip back into text.
    func handle(_ key: ComposerKey) -> Outcome {
        guard let needs else { return .unhandled }
        let draft = needs.draft
        if key == .history { openHistory(); return .handled }
        if key == .shiftTab { return .cycleMode }
        if pickerOpen, let picker {
            switch key {
            case .up: picker.move(-1); return .handled
            case .down: picker.move(1); return .handled
            case .enter, .tab: picker.chooseHighlighted(); return .handled
            case .escape: draft.pickerDismissed = true; return .handled
            case .backspaceOnEmpty, .history, .shiftTab: return .unhandled
            }
        }
        if draft.shellMode, key == .up || key == .down, draft.shellHistoryIndex != nil || (key == .up && draft.text.isEmpty) {
            return browseShellHistory(back: key == .up) ? .handled : .unhandled
        }
        switch key {
        case .enter: return .submit
        case .escape: return .leave
        case .backspaceOnEmpty:
            if draft.shellMode { needs.animate { draft.shellMode = false }; return .handled }
            guard let chip = draft.chip else { return .unhandled }
            needs.animate { draft.chip = nil }
            draft.text = "/" + chip.name
            draft.pickerDismissed = true
            return .handled
        default: return .unhandled
        }
    }

    // MARK: The `/` Picker

    var pickerOpen: Bool {
        guard let needs else { return false }
        let draft = needs.draft
        return draft.chip == nil && !draft.shellMode && needs.commands() != nil
            && SlashCommandRules.query(for: draft.text, dismissed: draft.pickerDismissed) != nil && !(picker?.rows.isEmpty ?? true)
    }

    private func accept(_ entryID: String) {
        guard let needs, let entry = needs.commands()?.entry(id: entryID) else { return }
        needs.animate { needs.draft.chip = entry }
        needs.draft.text = ""
    }

    // MARK: Prompt history

    private func openHistory() {
        guard let needs else { return }
        // Return puts the prompt in the composer, ⇥ switches scope (ADRs 0093, 0101).
        history = PickerModel(placeholder: "Recent prompts", search: { [weak self] query in
            needs.prompts(query, self?.historyAll ?? false)
        }, onChoose: { [weak self] entry in
            self?.closeHistory()
            self?.restore(entry.keywords)
        }, onTab: { [weak self] _ in
            if needs.hasProject() { self?.historyAll.toggle() }
        })
    }

    /// Closes prompt history (Tab, Return or Esc) and puts the cursor back in the composer.
    func closeHistory() {
        history?.cancel()
        history = nil
        focus()
    }

    /// Puts a prompt back in the composer; a leading `/command` becomes its Chip again.
    private func restore(_ prompt: String) {
        guard let needs else { return }
        let draft = needs.draft
        if let commands = needs.commands(), let (entry, args) = SlashCommandRules.split(prompt, commands) {
            needs.animate { draft.chip = entry }
            draft.text = args
        } else {
            draft.chip = nil
            draft.text = prompt
        }
        draft.pickerDismissed = true
    }

    // MARK: Shell history

    /// ↑ shows the previous command, ↓ the next one, past the newest back to an empty field.
    private func browseShellHistory(back: Bool) -> Bool {
        guard let needs else { return false }
        let draft = needs.draft, history = needs.shellHistory()
        guard !history.isEmpty else { return false }
        let next = back ? min((draft.shellHistoryIndex ?? -1) + 1, history.count - 1) : (draft.shellHistoryIndex ?? 0) - 1
        draft.shellHistoryIndex = next < 0 ? nil : next
        let text = next < 0 ? "" : history[history.count - 1 - next]
        // Only for a change that comes: at the oldest command there's none, and the flag then waited for the user's own.
        draft.fillingFromHistory = text != draft.text
        draft.text = text
        return true
    }
}
