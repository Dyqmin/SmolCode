import AppCore
import Foundation
import Observation

/// App-level actions a command can trigger.
public enum AppIntent: Sendable, Hashable {
    case newSession
    case switchModel
    /// `/plan`: toggle plan mode (ADR 0072).
    case planMode
    /// `/btw`: ask in a side chat (ADR 0074).
    case sideChat
    /// `/goal`: work towards something, turn after turn (ADR 0226).
    case goal
    case openView(ViewID)
}

/// Identifies a native view (cost, context, MCP editor, …).
public struct ViewID: Sendable, Hashable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let context = ViewID(rawValue: "context")
    public static let usage = ViewID(rawValue: "usage")
    /// The MCP servers editor (ADR 0130).
    public static let mcp = ViewID(rawValue: "mcp")
}

/// What running a command does (docs/architecture/commands.md).
public enum CommandHandler: Sendable, Hashable {
    case prompt(String)      // send as a message via the Runner
    case intent(AppIntent)   // new session, switch model, open view…
    case nativeView(ViewID)  // cost, context, MCP editor…
    case operation(AgentOperation)  // the harness does it; the Runner knows how it's asked
    case terminalFallback    // open the Session in the terminal and run it there
}

public enum CommandSource: String, Sendable, Codable, CaseIterable {
    case builtIn, custom, skill, plugin, app, mod

    /// Custom commands, skills and plugins share one namespace in the CLI; a name resolves to one of them.
    public var isFileBased: Bool { self == .custom || self == .skill || self == .plugin }
}

public enum CommandScope: String, Sendable, Codable {
    case user, project
}

/// One registry entry. `name` is without the leading slash; plugin commands are `plugin:name`, commands in
/// subfolders are `folder:name`.
public struct CommandEntry: Sendable, Hashable, Identifiable {
    /// Unique across sources: a built-in and a custom command may share a name and both be listed.
    public var id: String { "\(source.rawValue)/\(scope?.rawValue ?? "-")/\(name)" }
    public var name: String
    public var summary: String?
    public var argumentHint: String?
    public var source: CommandSource
    public var scope: CommandScope?
    public var handler: CommandHandler
    /// `user-invocable: false` hides the entry from the Picker. It stays in the registry.
    public var userInvocable: Bool
    /// `disable-model-invocation: true` sets this to false. Informational for now.
    public var modelInvocable: Bool
    /// The `.md` / `SKILL.md` file the entry was discovered from, if any.
    public var fileURL: URL?

    /// The message's first word that asks for it: `/name`, or as its harness spells it.
    public var invocation: String { if case .prompt(let word) = handler { word } else { "/" + name } }

    public init(name: String, summary: String? = nil, argumentHint: String? = nil,
                source: CommandSource, scope: CommandScope? = nil, handler: CommandHandler,
                userInvocable: Bool = true, modelInvocable: Bool = true, fileURL: URL? = nil) {
        self.name = name
        self.summary = summary
        self.argumentHint = argumentHint
        self.source = source
        self.scope = scope
        self.handler = handler
        self.userInvocable = userInvocable
        self.modelInvocable = modelInvocable
        self.fileURL = fileURL
    }
}

/// A group of entries replaced as a whole: discovery output, the built-in list (step 20), app intents, mods.
public struct CommandLayer: Sendable, Hashable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let discovered = CommandLayer(rawValue: "discovered")
    public static let builtIns = CommandLayer(rawValue: "builtIns")
    /// Where `register(_:)` puts single entries.
    public static let registered = CommandLayer(rawValue: "registered")
}

/// Name-conflict rules (docs/architecture/commands.md, "Discovery").
public enum CommandResolution {
    /// Order among file-based sources for the same name and scope. Skill over custom is verified (cli-facts);
    /// plugin last is a guess (only a subfolder command `x:y` can collide with plugin `x`).
    static func rank(_ source: CommandSource) -> Int {
        switch source {
        case .skill: 0
        case .custom: 1
        case .plugin: 2
        case .app: 3
        case .mod: 4
        case .builtIn: 5
        }
    }

    /// - File-based entries (custom, skill, plugin) share one namespace per name: project beats user, then
    ///   skill beats custom beats plugin. Among exact ties the first one wins.
    /// - Other sources keep one entry per (name, source), the last one given.
    /// - Entries that differ in that grouping all stay (they're labeled by source in the Picker).
    /// Output is sorted by name, then by the precedence above.
    public static func resolve(_ entries: [CommandEntry]) -> [CommandEntry] {
        var fileBased: [String: CommandEntry] = [:]
        var others: [String: CommandEntry] = [:]
        for entry in entries {
            if entry.source.isFileBased {
                if let current = fileBased[entry.name], !precedes(entry, current) { continue }
                fileBased[entry.name] = entry
            } else {
                others["\(entry.source.rawValue)/\(entry.name)"] = entry
            }
        }
        return (Array(fileBased.values) + Array(others.values)).sorted { a, b in
            a.name != b.name ? a.name < b.name : precedes(a, b)
        }
    }

    /// True if `a` strictly wins over `b`.
    static func precedes(_ a: CommandEntry, _ b: CommandEntry) -> Bool {
        let scopeA = a.scope == .project ? 0 : 1, scopeB = b.scope == .project ? 0 : 1
        if a.source.isFileBased && b.source.isFileBased && scopeA != scopeB { return scopeA < scopeB }
        return rank(a.source) < rank(b.source)
    }
}

/// Every command is data in this registry, including built-ins. Entries arrive in layers (discovery, the
/// built-in list, …) and are merged with `CommandResolution`.
@MainActor @Observable
public final class CommandRegistry {
    /// All resolved entries, sorted by name. Includes entries hidden from the Picker.
    public private(set) var entries: [CommandEntry] = []
    @ObservationIgnored private var layers: [CommandLayer: [CommandEntry]] = [:]
    @ObservationIgnored private var layerOrder: [CommandLayer] = []

    public init() {}

    /// What the `/` Picker lists: entries without `user-invocable: false`.
    public var pickerEntries: [CommandEntry] { entries.filter(\.userInvocable) }

    /// The entry `/name` runs, by precedence (file-based first, then app, mod, built-in).
    public func entry(named name: String) -> CommandEntry? {
        entries.first { $0.name == name }
    }

    public func entry(id: String) -> CommandEntry? { entries.first { $0.id == id } }

    /// The command a message's first word asks for, as `/name` or as its harness spells it. A path isn't one.
    public func entry(invokedBy word: String) -> CommandEntry? {
        if word.hasPrefix("/"), let entry = entry(named: String(word.dropFirst())) { return entry }
        return entries.first { $0.invocation == word }
    }

    /// Replaces one layer (for example `.discovered` after each discovery run).
    public func setEntries(_ newEntries: [CommandEntry], for layer: CommandLayer) {
        if layers[layer] == nil { layerOrder.append(layer) }
        layers[layer] = newEntries
        entries = CommandResolution.resolve(layerOrder.flatMap { layers[$0] ?? [] })
    }

    /// Adds one entry to the `.registered` layer.
    public func register(_ entry: CommandEntry) {
        var current = layers[.registered] ?? []
        current.removeAll { $0.name == entry.name && $0.source == entry.source && $0.scope == entry.scope }
        current.append(entry)
        setEntries(current, for: .registered)
    }
}
