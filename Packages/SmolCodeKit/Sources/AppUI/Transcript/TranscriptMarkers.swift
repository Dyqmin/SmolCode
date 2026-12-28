import AppCore
import ReadModel

/// What shows under a row: side chat markers by the row they follow and the side chat open in the panel (ADR 0074),
/// and a fork's "Forked from" line (ADR 0176).
struct RowMarkers: Equatable {
    /// How goals came to rest, by the last row they wrote (ADR 0226).
    var goals: [ByteOffset: [GoalOutcome]] = [:]
    var sideChats: [ByteOffset: [SideChatItem]] = [:]
    var open: SessionID?
    var fork: ForkMarker?
    /// The rows of `start_session` calls, and this nested Session's parent on its first row (ADR 0205).
    var nested: [ByteOffset: NestedCard] = [:]
    var startedFrom: ForkMarker?

    /// The rows that show a marker.
    var rows: Set<ByteOffset> {
        Set(sideChats.keys).union(goals.keys).union(nested.keys).union([fork?.row, startedFrom?.row].compactMap { $0 })
    }

    func forkMarker(under row: ByteOffset) -> ForkMarker? { fork?.row == row ? fork : nil }

    func signature(of row: ByteOffset) -> String {
        let side = (sideChats[row].map { $0.map { $0.id.rawValue + ($0.id == open ? "*" : "") + $0.question }.joined(separator: ",") } ?? "")
            + (goals[row].map { "|goals:" + $0.map { "\($0.anchor)" + $0.text }.joined(separator: ",") } ?? "")
        if let card = nested[row] { return side + "|nested:" + card.signature }
        guard let fork = forkMarker(under: row) else { return side }
        return side + "|fork:" + fork.parent.rawValue + fork.title
    }
}

/// The line under the last row a fork copied: "Forked from <parent>" (ADR 0176).
struct ForkMarker: Equatable {
    var row: ByteOffset
    var parent: SessionID
    var title: String
}
