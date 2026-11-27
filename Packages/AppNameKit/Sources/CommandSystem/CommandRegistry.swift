import AppCore

/// App-level actions a command can trigger.
public enum AppIntent: Sendable, Hashable {
    case newSession
    case switchModel
    case openView(ViewID)
}

/// Identifies a native view (cost, context, MCP editor, …).
public struct ViewID: Sendable, Hashable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// What running a command does (docs/architecture/commands.md).
public enum CommandHandler: Sendable, Hashable {
    case prompt(String)      // send as a message via the Runner
    case intent(AppIntent)   // new session, switch model, open view…
    case nativeView(ViewID)  // cost, context, MCP editor…
    case terminalFallback    // open the Session in the terminal and run it there
}

public enum CommandSource: String, Sendable, Codable {
    case builtIn, custom, skill, plugin, app, mod
}

public enum CommandScope: String, Sendable, Codable {
    case user, project
}

/// One registry entry. `name` is without the leading slash; plugin commands are `plugin:name`.
public struct CommandEntry: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var summary: String?
    public var argumentHint: String?
    public var source: CommandSource
    public var scope: CommandScope?
    public var handler: CommandHandler

    public init(name: String, summary: String? = nil, argumentHint: String? = nil,
                source: CommandSource, scope: CommandScope? = nil, handler: CommandHandler) {
        self.name = name
        self.summary = summary
        self.argumentHint = argumentHint
        self.source = source
        self.scope = scope
        self.handler = handler
    }
}

/// Every command is data in this registry, including built-ins.
public final class CommandRegistry {
    public private(set) var entries: [String: CommandEntry] = [:]

    public init() {}

    public func register(_ entry: CommandEntry) {
        entries[entry.name] = entry
    }
}
