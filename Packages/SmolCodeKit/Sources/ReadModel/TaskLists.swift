import AppCore
import Foundation

/// The Task list: the checklist Claude keeps while it works (glossary). Rebuilt from the calls that change it
/// (cli-facts, "Task lists"), deterministically, like the Catch-up card.
public struct TaskList: Sendable, Equatable {
    public var items: [TaskListItem] = []

    public init(items: [TaskListItem] = []) { self.items = items }

    public var completed: Int { items.filter { $0.status == .completed }.count }
    /// The item being worked on: the first in progress.
    public var current: TaskListItem? { items.first { $0.status == .inProgress } }
    public var isDone: Bool { !items.isEmpty && items.allSatisfy { $0.status == .completed } }
}

public struct TaskListItem: Sendable, Equatable {
    public enum Status: String, Sendable { case pending, inProgress, completed }
    /// `TaskCreate`'s id ("1", "2", …); nil for lists sent whole.
    public var id: String?
    public var text: String
    public var status: Status

    public init(id: String? = nil, text: String, status: Status) {
        self.id = id
        self.text = text
        self.status = status
    }
}

/// One call that changes the Task list, as the outline sees it (metadata only).
public struct TaskListCall: Sendable, Equatable {
    public var name: String
    public var toolUseID: String?
    /// Offset of the assistant line with the `tool_use` block.
    public var callOffset: ByteOffset
    /// Offset of the user line with its `tool_result`, once it arrived.
    public var resultOffset: ByteOffset?
    public var isError: Bool

    public init(name: String, toolUseID: String?, callOffset: ByteOffset, resultOffset: ByteOffset? = nil, isError: Bool = false) {
        self.name = name
        self.toolUseID = toolUseID
        self.callOffset = callOffset
        self.resultOffset = resultOffset
        self.isError = isError
    }
}

public enum TaskLists {
    /// The desktop app's plan tool (its own MCP server, `{items}` or `{advance}`).
    public static let updatePlan = "mcp__ccd_turn__update_plan"
    /// The CLI's tools: `TodoWrite` sends the whole list; `TaskCreate` / `TaskUpdate` change one item.
    public static let tools: Set<String> = [updatePlan, "TodoWrite", "TaskCreate", "TaskUpdate"]

    public static func isTaskListTool(_ name: String?) -> Bool { name.map(tools.contains) ?? false }

    /// Applies one call. `result` is its tool result text (TaskCreate's says the id: "Task #3 created …").
    /// Unknown shapes change nothing.
    public static func apply(_ list: inout TaskList, name: String, input: JSONValue, result: String?) {
        switch name {
        case updatePlan:
            if let items = input["items"]?.arrayValue {
                list.items = items.compactMap { item($0, textKey: "content") }
            }
            if input["advance"]?.boolValue == true { advance(&list) }
        case "TodoWrite":
            if let todos = input["todos"]?.arrayValue {
                list.items = todos.compactMap { item($0, textKey: "content") }
            }
        case "TaskCreate":
            guard let subject = input["subject"]?.stringValue else { return }
            let id = result.flatMap(createdID) ?? String((list.items.compactMap { $0.id.flatMap(Int.init) }.max() ?? 0) + 1)
            list.items.append(TaskListItem(id: id, text: subject, status: status(input["status"]?.stringValue) ?? .pending))
        case "TaskUpdate":
            guard let id = input["taskId"]?.stringValue, let i = list.items.firstIndex(where: { $0.id == id }) else { return }
            if input["status"]?.stringValue == "deleted" {
                list.items.remove(at: i)
                return
            }
            if let s = status(input["status"]?.stringValue) { list.items[i].status = s }
            if let subject = input["subject"]?.stringValue, !subject.isEmpty { list.items[i].text = subject }
        default:
            break
        }
    }

    /// `update_plan`'s `{advance: true}`: the step in progress is done, the next pending one starts.
    static func advance(_ list: inout TaskList) {
        if let i = list.items.firstIndex(where: { $0.status == .inProgress }) {
            list.items[i].status = .completed
            if let next = list.items[(i + 1)...].firstIndex(where: { $0.status == .pending }) {
                list.items[next].status = .inProgress
            }
        } else if let next = list.items.firstIndex(where: { $0.status == .pending }) {
            list.items[next].status = .inProgress
        }
    }

    static func item(_ v: JSONValue, textKey: String) -> TaskListItem? {
        guard let text = v[textKey]?.stringValue else { return nil }
        return TaskListItem(text: text, status: status(v["status"]?.stringValue) ?? .pending)
    }

    static func status(_ s: String?) -> TaskListItem.Status? {
        switch s {
        case "pending": .pending
        case "in_progress": .inProgress
        case "completed": .completed
        default: nil
        }
    }

    /// "Task #12 created successfully: …" → "12".
    static func createdID(_ text: String) -> String? {
        guard let hash = text.range(of: "Task #") else { return nil }
        let digits = text[hash.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }

    /// The list after `calls` (in file order), starting from `start`. Reads the calls' lines in one pass. A
    /// failed call changes nothing.
    public static func fold(_ calls: [TaskListCall], from start: TaskList = TaskList(), reader: TranscriptFileReader,
                            after: ((TaskListCall, TaskList) -> Void)? = nil) -> TaskList {
        guard !calls.isEmpty else { return start }
        var inputs: [String: (String, JSONValue)] = [:]
        var results: [String: String] = [:]
        let wanted = Set(calls.compactMap(\.toolUseID))
        let offsets = Array(Set(calls.flatMap { [$0.callOffset] + ($0.resultOffset.map { [$0] } ?? []) })).sorted()
        try? reader.forEachEntry(at: offsets) { entry in
            switch entry {
            case .assistant(_, let blocks):
                for case .toolUse(let id, let name, let input) in blocks where wanted.contains(id) { inputs[id] = (name, input) }
            case .toolResults(_, let rs):
                for r in rs where wanted.contains(r.toolUseID) { results[r.toolUseID] = r.text }
            default:
                break
            }
        }
        var list = start
        for call in calls {
            if !call.isError, let id = call.toolUseID, let (name, input) = inputs[id] {
                apply(&list, name: name, input: input, result: results[id])
            }
            after?(call, list)
        }
        return list
    }
}
