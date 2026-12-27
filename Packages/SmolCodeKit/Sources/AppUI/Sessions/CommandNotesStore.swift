import AppCore
import Foundation
import Runners

/// What became of commands the agent left running (ADRs 0225, 0230): what it hasn't been told yet, and which ones the app had stopped.
/// Both are kept over a restart: quitting ends the commands too.
@MainActor
final class CommandNotesStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    // MARK: Notes for the agent

    private var notes: [String: [String]] {
        get { (defaults.dictionary(forKey: "commandNotes") as? [String: [String]]) ?? [:] }
        set { defaults.set(newValue, forKey: "commandNotes") }
    }

    func waiting(for id: SessionID) -> [String] { notes[id.rawValue] ?? [] }

    func add(_ lines: [String], for id: SessionID) {
        guard !lines.isEmpty else { return }
        notes[id.rawValue] = (waiting(for: id) + lines).suffix(CommandNotes.limit)
    }

    /// Before the app stops a Session's process: what ends with it, noted now, as the Session may not be followed until the end.
    func processEnds(_ runtime: SessionRuntime?) {
        guard let runtime else { return }
        add(runtime.takeRunningCommands().map { CommandNotes.line($0, .processEnded) }, for: runtime.sessionID)
    }

    /// The message with what became of the commands in front, hidden; `count`: how many notes that took. A `/command` has to
    /// come first, so it goes alone.
    func adding(to prompt: String, for id: SessionID) -> (text: String, count: Int) {
        let notes = waiting(for: id)
        guard !notes.isEmpty, !prompt.hasPrefix("/") else { return (prompt, 0) }
        return (CommandNotes.reminder(notes) + prompt, notes.count)
    }

    func delivered(_ count: Int, to id: SessionID) {
        guard count > 0 else { return }
        let left = Array(waiting(for: id).dropFirst(count))
        notes[id.rawValue] = left.isEmpty ? nil : left
    }

    // MARK: Stopped ones

    private var stopped: [String] { defaults.stringArray(forKey: "stoppedCommands") ?? [] }

    /// Codex writes a command the app had stopped as failed, with whatever exit code the signal left (codex-facts): only the app knows.
    /// The latest ones are kept.
    func note(command: String, stopped isStopped: Bool, in id: SessionID) {
        let key = id.rawValue + "|" + command
        let others = stopped.filter { $0 != key }
        defaults.set(Array((isStopped ? others + [key] : others).suffix(CommandNotes.stoppedLimit)), forKey: "stoppedCommands")
    }

    func wasStopped(command: String, in id: SessionID) -> Bool { stopped.contains(id.rawValue + "|" + command) }
}
