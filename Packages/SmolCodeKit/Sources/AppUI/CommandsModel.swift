import AppCore
import CommandSystem
import Foundation

/// What the Picker adds to a harness's commands (`HarnessDriver.commands`): their rows, and which were used last.
@MainActor @Observable
final class CommandsModel {
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var recency: [String: Date] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let saved = defaults.dictionary(forKey: "commandRecency") as? [String: Date] { recency = saved }
    }

    func noteUsed(_ entry: CommandEntry) {
        recency[entry.id] = Date()
        defaults.set(recency, forKey: "commandRecency")
    }

    func pickerEntries(_ registry: CommandRegistry) -> [PickerEntry] {
        registry.pickerEntries.map { e in
            let source: String = switch e.source {
            case .skill: "skill"
            case .custom: "command"
            case .plugin: "plugin"
            case .builtIn: e.handler == .terminalFallback ? "built-in · terminal" : "built-in"
            default: e.source.rawValue
            }
            return PickerEntry(id: e.id, title: "/" + e.name, subtitle: e.summary,
                               keywords: e.name,
                               badge: [source, e.scope?.rawValue].compactMap { $0 }.joined(separator: " · "),
                               inline: true)
        }
    }
}
