/// A Codex tool item (a command, a patch, a tool call) as the app shows it. The live events and the rollout lines hold the
/// same items, spelled differently (`commandExecution` / `CommandExecution`, `commandActions` / `parsed_cmd`); both are
/// read here, so a step looks the same while it runs and once it's in the file (codex-facts.md).
public enum CodexItem {
    /// What the app calls it, what it does, and its input.
    public struct Call: Sendable, Equatable {
        public var name: String
        public var kind: ToolKind
        public var input: JSONValue
    }

    /// The item's type in the rollout's spelling.
    public static func type(_ item: JSONValue) -> String? {
        item["type"]?.stringValue.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// The calls a tool item makes: one, or one per file of a patch. Empty for a patch without changes.
    public static func calls(_ item: JSONValue) -> [Call] {
        switch type(item) {
        case "CommandExecution":
            return [command(item["command"] ?? .null, actions: (item["parsed_cmd"] ?? item["commandActions"])?.arrayValue ?? [])]
        case "FileChange":
            if let changes = item["changes"]?.arrayValue {
                return changes.sorted { path($0) < path($1) }.map { c in
                    change(path: path(c), type: c["kind"]?["type"]?.stringValue, movedTo: c["kind"]?["move_path"]?.stringValue,
                           text: c["diff"]?.stringValue ?? "")
                }
            }
            return (item["changes"]?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { path, c in
                change(path: path, type: c["type"]?.stringValue, movedTo: c["move_path"]?.stringValue,
                       text: (c["content"] ?? c["unified_diff"])?.stringValue ?? "")
            }
        case "DynamicToolCall":
            // With its namespace it's named like an MCP tool, so an App tool has the name it has with Claude Code.
            let tool = item["tool"]?.stringValue ?? "tool"
            return [Call(name: item["namespace"]?.stringValue.map { "mcp__\($0)__\(tool)" } ?? tool, kind: .other, input: item["arguments"] ?? .null)]
        case "McpToolCall":
            return [Call(name: "mcp__\(item["server"]?.stringValue ?? "?")__\(item["tool"]?.stringValue ?? "?")", kind: .other,
                         input: item["arguments"] ?? .null)]
        case "Extension" where item["kind"]?.stringValue == "clock.sleep":
            return [Call(name: "Sleep", kind: .other, input: item)]  // live, it's a `sleep` item
        case let type:
            // An item this build doesn't know is a step under its own name, like an unknown Claude tool.
            return [Call(name: type ?? "tool", kind: .other, input: item)]
        }
    }

    private static func path(_ change: JSONValue) -> String { change["path"]?.stringValue ?? "" }

    /// Codex reads and searches with shell commands, and says what each one does. A command is a read or a search only
    /// when all its parts are.
    public static func command(_ command: JSONValue, actions: [JSONValue]) -> Call {
        let script = script(command)
        let types = Set(actions.map { $0["type"]?.stringValue ?? "unknown" })
        if types == ["read"] {
            let names = actions.compactMap { $0["name"]?.stringValue ?? $0["path"]?.stringValue }
            return Call(name: "Read", kind: .read, input: ["file_path": .string(names.joined(separator: ", "))])
        }
        if !types.isEmpty, types.isSubset(of: ["read", "search", "list_files", "listFiles"]) {
            return Call(name: "Search", kind: .search, input: ["command": .string(script)])
        }
        return Call(name: "Shell", kind: .execute, input: ["command": .string(script)])
    }

    /// The script the model wrote, without the shell around it (`/bin/zsh -lc '<script>'`): an argument list on disk, one
    /// quoted string live. A string that isn't plainly that is shown whole.
    public static func script(_ command: JSONValue) -> String {
        if let argv = command.arrayValue?.compactMap(\.stringValue) {
            return argv.count == 3 && argv[1] == "-lc" ? argv[2] : argv.joined(separator: " ")
        }
        guard let line = command.stringValue else { return "" }
        guard let flag = line.range(of: " -lc "), line[..<flag.lowerBound].allSatisfy({ !$0.isWhitespace }) else { return line }
        let rest = line[flag.upperBound...]
        guard let quote = rest.first, rest.count >= 2, rest.last == quote else {
            return rest.contains(where: \.isWhitespace) || rest.contains("'") || rest.contains("\"") ? line : String(rest)
        }
        let inner = rest.dropFirst().dropLast()
        if quote == "'" { return inner.contains("'") ? line : String(inner) }
        guard quote == "\"" else { return line }
        var out = "", escaped = false
        for c in inner {
            if escaped {
                if !"\"\\$`".contains(c) { out.append("\\") }
                out.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "\"" {
                return line  // quoting changes inside: not one plain string
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// One file of a patch, in the input shape the app's diffs read (`FileChanges.edits`): a new file is a `Write`, a changed
    /// one a `MultiEdit` with one edit per hunk. `text` is the file's content, or for a change the unified diff.
    private static func change(path: String, type: String?, movedTo: String?, text: String) -> Call {
        switch type {
        case "add":
            return Call(name: "Write", kind: .edit, input: ["file_path": .string(path), "content": .string(text)])
        case "delete":
            return Call(name: "Edit", kind: .delete, input: ["file_path": .string(path), "old_string": .string(text), "new_string": ""])
        default:
            let edits = hunks(text).map { hunk -> JSONValue in ["old_string": .string(hunk.old), "new_string": .string(hunk.new)] }
            return Call(name: "MultiEdit", kind: .edit, input: ["file_path": .string(movedTo ?? path), "edits": .array(edits)])
        }
    }

    /// The text before and after each hunk of a unified diff (without file headers, as Codex writes it).
    static func hunks(_ diff: String) -> [(old: String, new: String)] {
        var out: [(old: [Substring], new: [Substring])] = []
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") { out.append(([], [])); continue }
            guard !out.isEmpty, let mark = line.first else { continue }
            switch mark {
            case "-": out[out.count - 1].old.append(line.dropFirst())
            case "+": out[out.count - 1].new.append(line.dropFirst())
            case " ":
                out[out.count - 1].old.append(line.dropFirst())
                out[out.count - 1].new.append(line.dropFirst())
            default: break  // "\ No newline at end of file"
            }
        }
        return out.map { ($0.old.joined(separator: "\n"), $0.new.joined(separator: "\n")) }
    }
}
