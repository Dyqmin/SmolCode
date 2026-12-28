import Foundation
import ReadModel

/// How the table's rows changed when only their end did: the transcript's rows, then the tail's. A value, with no table: the
/// coordinator applies it.
struct TranscriptRowsUpdate {
    /// The first `same` rows are the same, and the ones up to `kept` are the same rows with more lines. The rest are others.
    let same: Int, kept: Int
    /// The first `keptTail` tail rows are the same rows, maybe with new content.
    let keptTail: Int
    private let old: [TranscriptRow], new: [TranscriptRow]
    private let oldTailCount: Int, newTailCount: Int

    /// Nil when it isn't clearly the end that changed (a rewind, a branch, another setting for the whole transcript, a first
    /// read): the table is reloaded then.
    init?(from old: [TranscriptRow], tail oldTail: [TailRow] = [], to new: [TranscriptRow], tail newTail: [TailRow] = []) {
        var same = 0
        while same < min(old.count, new.count), old[same] == new[same] { same += 1 }
        guard same > 0, old.count - same <= Self.mostReplaced, new.count - same <= 100,
              new.count > same || old.count == same else { return nil }
        var kept = same
        while kept < min(old.count, new.count), old[kept].id == new[kept].id { kept += 1 }
        var keptTail = 0
        while keptTail < min(oldTail.count, newTail.count), oldTail[keptTail].id == newTail[keptTail].id { keptTail += 1 }
        self.same = same
        self.kept = kept
        self.keptTail = keptTail
        self.old = old
        self.new = new
        oldTailCount = oldTail.count
        newTailCount = newTail.count
    }

    /// More of the old rows changed than this: not a change of the end. The rows that may change are ones measured for real.
    static let mostReplaced = TranscriptRowHeights.measuredTail

    /// The table's old rows that may change height or go.
    var changing: IndexSet { IndexSet(integersIn: same..<max(same, old.count + oldTailCount)) }

    /// By the old rows' indexes.
    var removed: IndexSet {
        var rows = IndexSet(integersIn: kept..<old.count)
        rows.insert(integersIn: (old.count + keptTail)..<(old.count + oldTailCount))
        return rows
    }

    /// By the new rows' indexes.
    var added: IndexSet {
        var rows = IndexSet(integersIn: kept..<new.count)
        rows.insert(integersIn: (new.count + keptTail)..<(new.count + newTailCount))
        return rows
    }

    /// The tail rows that stay, by the new rows' indexes.
    var keptTailRows: IndexSet { IndexSet(integersIn: new.count..<(new.count + keptTail)) }

    /// Where the table's old row `row` is afterwards: its own index when it's gone.
    func index(after row: Int) -> Int {
        if row < kept { return row }
        if row >= old.count { return row - old.count + new.count }
        return new[kept...].firstIndex { $0.id == old[row].id } ?? row
    }
}
