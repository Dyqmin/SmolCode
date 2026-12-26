import AppCore
import Foundation

/// The turns of a Codex conversation, which Codex forks between (ADR 0218): the transcript's lines say which turn they're of.
public struct CodexTurns: Sendable, Equatable {
    public struct Turn: Sendable, Equatable {
        public var id: String
        /// The entry ID of its last line, for the preview's cut (`TranscriptOutlineBuilder.offset(ofLine:)`).
        public var lastLine: String?
        /// Codex wrote its end. False for a running turn, and for one its process died in.
        public var hasEnded = false
        fileprivate var lastPrompt = 0
    }

    public private(set) var turns: [Turn] = []
    private var places: [String: (turn: Int, line: Int)] = [:]

    public init() {}

    public static func == (a: CodexTurns, b: CodexTurns) -> Bool { a.turns == b.turns }

    /// The turn a line is of, by its entry ID (a patch's calls and a result have the line's with a `#` part). `isSplit`: the user
    /// wrote again later in the turn, so a fork that keeps the turn keeps that too.
    public func turn(ofLine id: String) -> (turn: Turn, isSplit: Bool)? {
        guard let place = places[String(id.prefix { $0 != "#" })] else { return nil }
        let turn = turns[place.turn]
        return (turn, turn.lastPrompt > place.line)
    }

    mutating func append(_ payload: JSONValue) {
        guard let id = payload["turn_id"]?.stringValue else { return }
        let index: Int
        if let known = turns.lastIndex(where: { $0.id == id }) { index = known } else {
            turns.append(Turn(id: id))
            index = turns.count - 1
        }
        switch payload["type"]?.stringValue {
        case "task_complete", "turn_aborted": turns[index].hasEnded = true
        case "item_completed":
            guard let item = payload["item"], let line = item["id"]?.stringValue else { return }
            let place = places.count + 1
            places[line] = (index, place)
            // A command that outlived its turn is written among a later one's lines.
            if index == turns.count - 1 { turns[index].lastLine = line }
            if item["type"]?.stringValue == "UserMessage" { turns[index].lastPrompt = place }
        default: break
        }
    }
}
