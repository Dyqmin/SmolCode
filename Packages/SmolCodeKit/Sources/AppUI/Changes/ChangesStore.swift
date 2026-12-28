import AppCore
import Foundation
import Observation
import ReadModel

/// The files the selected Session changed (ADR 0145): read when it's selected, after each turn, and while the Changes tab shows them.
@MainActor @Observable
final class ChangesStore {
    /// Nil until read.
    private(set) var files: [FileChange]? {
        didSet { version += 1 }
    }
    /// Bumped when `files` is set (cheaper to watch than the edits themselves).
    private(set) var version = 0

    /// Files and lines, for the header's count.
    var totals: (files: Int, added: Int, removed: Int)? {
        files.map { c in (c.count, c.reduce(0) { $0 + $1.added }, c.reduce(0) { $0 + $1.removed }) }
    }

    /// Another Session is selected.
    func forget() { files = nil }

    /// Reads them off the main actor. `lines`: where the edits are, if the open transcript's outline knows; else the whole file is read
    /// for them. `isCurrent`: the Session is still the selected one when it's done. No file: it changed nothing yet.
    func read(_ transcript: URL?, _ lines: FileChanges.Lines? = nil, isCurrent: () -> Bool) async {
        guard let transcript else { files = []; return }
        let found = await Task.detached(priority: .userInitiated) {
            let reader = TranscriptFileReader(fileURL: transcript)
            return (try? lines.map { try FileChanges.read(reader, $0) } ?? FileChanges.read(reader)) ?? []
        }.value
        guard isCurrent(), found != files else { return }
        files = found
    }
}
