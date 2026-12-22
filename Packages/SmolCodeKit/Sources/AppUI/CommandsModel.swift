import AppCore
import CommandSystem
import Foundation
import Runners

/// The command registry as the UI uses it: discovered commands (files only, watched), built-ins learned from
/// the headless init event (persisted in the app's defaults), and the Picker's ranking (recently used first).
@MainActor @Observable
final class CommandsModel {
    let registry = CommandRegistry()
    @ObservationIgnored private var watcher: CommandDiscoveryWatcher?
    @ObservationIgnored private let defaults = UserDefaults.standard
    /// The discovery running now. A new one cancels it, so quick switches don't stack scans of every plugin's files,
    /// and an older result never lands over a newer one.
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var repos: [URL] = []
    @ObservationIgnored private var config: ClaudeConfigFolder = .default
    private(set) var recency: [String: Date] = [:]

    init() {
        if let saved = defaults.dictionary(forKey: "commandRecency") as? [String: Date] { recency = saved }
        refreshBuiltIns()
    }

    /// Re-runs discovery for the active Workspace's repos and Account and watches their folders. Reads files only.
    func setRepos(_ repos: [URL], config: ClaudeConfigFolder = .default) {
        guard repos != self.repos || config != self.config || watcher == nil else { return }
        self.repos = repos
        self.config = config
        let roots = DiscoveryRoots.default(config: config, repos: repos)
        scan?.cancel()
        scan = Task.detached(priority: .utility) { [weak self] in
            let found = CommandDiscovery.discover(roots)
            guard !Task.isCancelled else { return }  // a cancelled scan is incomplete
            await self?.show(found)
        }
        watcher?.stop()
        watcher = CommandDiscoveryWatcher(roots: roots) { [weak self] entries in
            Task { @MainActor in
                self?.registry.setEntries(entries, for: .discovered)
                self?.refreshBuiltIns()
            }
        }
        watcher?.start()
    }

    private func show(_ found: [CommandEntry]) {
        guard !Task.isCancelled else { return }
        registry.setEntries(found, for: .discovered)
        refreshBuiltIns()
    }

    deinit { scan?.cancel() }

    /// The headless init event lists what really works headless for this CLI version.
    func learn(from info: SystemInit) {
        let learned = BuiltInCommands.Learned(slashCommands: info.slashCommands, terminalSlashCommands: info.terminalSlashCommands,
                                              skills: info.skills, cliVersion: info.claudeCodeVersion)
        guard learned != storedLearned else { return }
        if let data = try? JSONEncoder().encode(learned) { defaults.set(data, forKey: "builtInsLearned") }
        refreshBuiltIns()
    }

    private var storedLearned: BuiltInCommands.Learned? {
        defaults.data(forKey: "builtInsLearned").flatMap { try? JSONDecoder().decode(BuiltInCommands.Learned.self, from: $0) }
    }

    private func refreshBuiltIns() {
        let fileBased = Set(registry.entries.filter(\.source.isFileBased).map(\.name))
        registry.setEntries(BuiltInCommands.entries(learned: storedLearned, fileBased: fileBased), for: .builtIns)
    }

    func noteUsed(_ entry: CommandEntry) {
        recency[entry.id] = Date()
        defaults.set(recency, forKey: "commandRecency")
    }

    /// Picker rows for the commands.
    func pickerEntries() -> [PickerEntry] {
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

    func entry(id: String) -> CommandEntry? { registry.entries.first { $0.id == id } }
    func entry(named name: String) -> CommandEntry? { registry.entry(named: name) }
}
