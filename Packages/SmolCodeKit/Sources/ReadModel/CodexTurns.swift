import AppCore
import Foundation

/// The turns of a Codex conversation, which Codex forks between (ADR 0039): the transcript's lines say which turn they're of.
public struct CodexTurns: Sendable, Equatable {
    public struct Turn: Sendable, Equatable {
        public var id: String
        /// The entry ID of its last line, for the preview's cut (`TranscriptOutlineBuilder.offset(ofLine:)`).
        public var lastLine: String?
        /// Codex wrote its end. False for a running turn, and for one its process died in.
        public var hasEnded = false
        /// A review: Codex can fork after it, but not rewind to before it.
        public var isReview = false
        /// The plan it ended with, in plan mode. A stopped turn proposes none.
        public var plan: Plan?
        fileprivate var firstPrompt = 0
        fileprivate var lastPrompt = 0
    }

    public struct Plan: Sendable, Equatable {
        public var id: String, text: String
    }

    /// The plan nobody has answered: the last turn ended with it, and no other began.
    public var waitingPlan: Plan? { turns.last.flatMap { $0.hasEnded ? $0.plan : nil } }

    public private(set) var turns: [Turn] = []
    /// The review going on. Its reviewer's lines have a turn ID of their own, which never gets an end.
    private var review: Int?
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

    /// The turn this message began; nil for one sent while a turn ran. A rewind takes whole turns away (ADR 0059).
    public func turn(begunBy id: String) -> Turn? {
        guard let place = places[id], turns[place.turn].firstPrompt == place.line else { return nil }
        return turns[place.turn]
    }

    mutating func append(_ payload: JSONValue) {
        guard let id = payload["turn_id"]?.stringValue else { return }
        let index: Int
        if let known = turns.lastIndex(where: { $0.id == id }) { index = known } else if let review { index = review } else {
            turns.append(Turn(id: id))
            index = turns.count - 1
        }
        switch payload["type"]?.stringValue {
        case "task_complete", "turn_aborted":
            guard turns[index].id == id else { return }
            turns[index].hasEnded = true
            if payload["type"] == "turn_aborted" { turns[index].plan = nil }
            if review == index { review = nil }
        case "item_completed":
            guard let item = payload["item"], let line = item["id"]?.stringValue else { return }
            let place = places.count + 1
            places[line] = (index, place)
            // A command that outlived its turn is written among a later one's lines.
            if index == turns.count - 1 { turns[index].lastLine = line }
            let type = item["type"]?.stringValue
            if type == "EnteredReviewMode" { (turns[index].isReview, review) = (true, index) }
            if type == "ExitedReviewMode" { review = nil }
            if type == "Plan", let text = item["text"]?.stringValue, !text.isEmpty { turns[index].plan = Plan(id: line, text: text) }
            if type == "EnteredReviewMode" || type == "UserMessage" && turns[index].id == id {
                if turns[index].firstPrompt == 0 { turns[index].firstPrompt = place }
                turns[index].lastPrompt = place
            }
        default: break
        }
    }
}
