import AppCore
import Foundation
import ReadModel

/// A file a reply changed, for the card at its end (ADR 0150): lines added and removed by its edits that didn't fail, summed over the reply.
struct ReplyFileChange: Equatable, Sendable {
    var path: String
    var added: Int
    var removed: Int
}

/// The files each reply group changed: what its edit steps did, read off the main actor with the outline, and the sums already made.
struct ReplyChangedFiles {
    /// The tool call of an edit step.
    struct EditCall: Hashable, Sendable { var line: ByteOffset; var toolUse: String }
    typealias Steps = [EditCall: [ReplyFileChange]]

    private var steps: Steps = [:]
    /// By row: kept across updates (a streaming turn changes the transcript ten times a second, and the groups before it don't change).
    private var byRow: [ByteOffset: [ReplyFileChange]] = [:]

    func known(_ row: TranscriptRow) -> [ReplyFileChange]? { byRow[row.id] }

    /// `group`: the reply's rows; empty when `row` isn't its last one, or its turn isn't over.
    mutating func changes(of group: ArraySlice<TranscriptRow>, endingAt row: TranscriptRow, file: URL) -> [ReplyFileChange] {
        var changes: [ReplyFileChange] = []
        for call in group.flatMap(Self.editCalls) {
            let step = steps[call] ?? Self.read(call, TranscriptFileReader(fileURL: file))
            steps[call] = step
            for change in step { Self.add(change, to: &changes) }
        }
        byRow[row.id] = changes
        return changes
    }

    mutating func add(_ read: Steps, fromStart: Bool) {
        if fromStart { steps = read } else { steps.merge(read) { $1 } }
    }

    /// A reply's files depend on its rows and on the rows up to the next prompt: the replies that end before the first changed row (next step
    /// cards aside) keep theirs.
    mutating func rowsChange(from old: [TranscriptRow], to new: [TranscriptRow]) {
        var first = zip(old.indices, zip(old, new)).first { $1.0 != $1.1 }?.0 ?? min(old.count, new.count)
        first -= 1
        while first > 0, case .nextStep = old[first] { first -= 1 }
        forget(from: max(0, first), of: old)
    }

    /// Whether the last reply lists its files depends on its turn being over.
    mutating func forgetLastReply(of rows: [TranscriptRow]) { forget(from: rows.lastIndex(where: \.startsTurn) ?? 0, of: rows) }

    private mutating func forget(from index: Int, of rows: [TranscriptRow]) {
        guard !byRow.isEmpty, index < rows.count else { return }
        for r in rows[index...] { byRow.removeValue(forKey: r.id) }
    }

    // MARK: Reading

    /// The edit steps whose calls were written at `start` or later.
    static func read(in rows: [TranscriptRow], from start: ByteOffset, file: URL) async -> Steps {
        await Task.detached(priority: .userInitiated) {
            var calls: [EditCall] = []
            for r in rows.reversed() {
                if r.firstOffset < start, r.startsTurn { break }  // the turns before were read already
                calls += editCalls(in: r).filter { $0.line >= start }
            }
            guard !calls.isEmpty else { return [:] }
            let reader = TranscriptFileReader(fileURL: file)
            return calls.reduce(into: [:]) { $0[$1] = read($1, reader) }
        }.value
    }

    private static func editCalls(in row: TranscriptRow) -> [EditCall] {
        guard case .toolRun(let steps, _) = row else { return [] }
        return steps.compactMap { s in
            guard FileChanges.editToolNames.contains(s.name), !s.isError, let id = s.toolUseID else { return nil }
            return EditCall(line: s.callOffset, toolUse: id)
        }
    }

    private static func read(_ call: EditCall, _ reader: TranscriptFileReader) -> [ReplyFileChange] {
        guard case .assistant(_, let blocks)? = try? reader.entry(at: call.line) else { return [] }
        var changes: [ReplyFileChange] = []
        for case .toolUse(let id, let name, let input) in blocks where id == call.toolUse {
            for (path, edit) in FileChanges.edits(name: name, id: id, input: input, offset: call.line, failed: false) {
                add(ReplyFileChange(path: path, added: edit.lines.count { $0.kind == .added }, removed: edit.lines.count { $0.kind == .removed }), to: &changes)
            }
        }
        return changes
    }

    private static func add(_ change: ReplyFileChange, to changes: inout [ReplyFileChange]) {
        if let i = changes.firstIndex(where: { $0.path == change.path }) {
            changes[i].added += change.added
            changes[i].removed += change.removed
        } else {
            changes.append(change)
        }
    }
}

extension TranscriptRow {
    /// Whether it starts a new turn: a prompt, or a compaction (its own boundary).
    var startsTurn: Bool {
        switch self {
        case .prompt, .shell, .compaction, .compactSummary, .commandOutput, .goalTurn: true
        default: false  // a stop ends a turn but doesn't start one
        }
    }
}
