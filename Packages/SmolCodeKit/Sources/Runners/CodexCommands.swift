import AppCore
import Foundation

/// The commands running now, by item, subagents' too: Codex leaves them running when a turn is interrupted, and some are meant to outlive their
/// turn (ADR 0225). Each change returns what the app is told of it.
struct CodexCommands {
    struct Command {
        var thread: String, process: String
        /// The Session's turn it was started in, its subagents' commands too.
        var turn: String?
        var shown: RunningCommand
        var output = ""
        /// Its turn is over and it runs on.
        var outlived = false
        var stop: Stop?
    }
    enum Stop { case turn, user }
    private static let outputLimit = 16_000

    private var running: [String: Command] = [:]
    /// What was last told of those that outlived their turn.
    private var told: [RunningCommand] = []

    var anyOutlived: Bool { running.values.contains(where: \.outlived) }
    subscript(id: String) -> Command? { running[id] }

    /// Not those an earlier turn left running: a server isn't this turn's.
    func started(in turn: String) -> [String] { running.filter { $0.value.turn == turn }.map(\.key) }
    /// Those whose turn isn't known to be over.
    func inTurn(of thread: String) -> [String] { running.filter { $0.value.thread == thread && !$0.value.outlived }.map(\.key) }

    mutating func start(_ item: JSONValue, thread: String, turn: String?, bySubagent: Bool) {
        guard CodexItem.type(item) == "CommandExecution", let id = item["id"]?.stringValue,
              let process = item["processId"]?.stringValue else { return }
        running[id] = Command(thread: thread, process: process, turn: turn,
                              shown: RunningCommand(id: id, command: CodexItem.script(item["command"] ?? .null), startedAt: Date(), bySubagent: bySubagent))
    }

    mutating func wrote(_ params: JSONValue) {
        guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue, running[id] != nil else { return }
        running[id]!.output += delta
        if running[id]!.output.utf8.count > 2 * Self.outputLimit { running[id]!.output = String(running[id]!.output.suffix(Self.outputLimit)) }
    }

    mutating func turnEnded(of thread: String) -> [RunnerEvent] {
        for (id, command) in running where command.thread == thread { running[id]?.outlived = true }
        return tell()
    }

    mutating func stop(_ id: String, by who: Stop) -> [RunnerEvent] {
        running[id]?.stop = who
        return [.commandStopped(id: id, true)] + tell()
    }

    /// It runs on.
    mutating func stopFailed(_ id: String) -> [RunnerEvent] {
        running[id]?.stop = nil
        return [.commandStopped(id: id, false)] + tell()
    }

    mutating func ended(_ id: String, exitCode: Int?) -> [RunnerEvent] {
        guard let command = running.removeValue(forKey: id) else { return [] }
        let wasTold = told.contains { $0.id == id }
        return (wasTold ? [.commandEnded(id: id, command.stop == .user ? .stoppedByUser : .exited(exitCode))] : []) + tell()
    }

    mutating func processEnded() -> [RunnerEvent] {
        let ends = told.map { RunnerEvent.commandEnded(id: $0.id, .processEnded) }
        running = [:]
        return ends + tell()
    }

    /// One that goes with its stopped turn isn't told: it's over in a moment.
    private mutating func tell() -> [RunnerEvent] {
        let shown = running.values.filter { $0.outlived && $0.stop != .turn }.map { c in
            var command = c.shown
            command.isStopping = c.stop == .user
            return command
        }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        guard shown != told else { return [] }
        told = shown
        return [.runningCommands(shown)]
    }
}
