/// Names of the tools the app serves to its headless Sessions (App tools, ADR 0142). Built from `AppIdentity`, so
/// the app's name is never written here: servers are `<app>_<group>`, tools `mcp__<app>_<group>__<tool>`.
public enum AppToolNames {
    /// The servers' common start: the app's name, lowercased, then `_`.
    public static var serverPrefix: String { AppIdentity.name.lowercased() + "_" }

    /// The server of one group of App tools (`turn`, later `pr`, `session`, …).
    public static func server(_ group: String) -> String { serverPrefix + group }

    /// A tool as the CLI and the JSONL name it.
    public static func tool(_ group: String, _ name: String) -> String { "mcp__\(server(group))__\(name)" }

    /// `wrap_up`: the Next step card at the end of a turn (ADR 0142).
    public static var wrapUp: String { tool("turn", "wrap_up") }

    /// `get_status`: the Session's pull requests and their checks (ADR 0178).
    public static var getStatus: String { tool("pr", "get_status") }

    /// `start_session` and `dismiss_task`: nested Sessions (ADR 0205).
    public static var startSession: String { tool("session", "start_session") }
    public static var handOff: String { tool("session", "hand_off_to_session") }
    public static var dismissTask: String { tool("session", "dismiss_task") }
    /// `message_session`: a follow-up to a nested Session (ADR 0206).
    public static var messageSession: String { tool("session", "message_session") }
}
