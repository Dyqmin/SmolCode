import Files
import Foundation

/// How many lines untracked files have, for the Git list's `+N` (ADR 0145): counted for the rows it shows, as a folder can hold thousands.
@MainActor @Observable
final class UntrackedLineCounts {
    /// Nil: binary or too large.
    private(set) var known: [String: Int?] = [:]
    /// Bumped when counts come in (the list's rows on screen show them).
    private(set) var generation = 0

    @ObservationIgnored private var folder: URL?
    /// The dates they were counted at.
    @ObservationIgnored private var dates: [String: Date?] = [:]
    @ObservationIgnored private var wanted: Set<String> = []
    @ObservationIgnored private var counting: Set<String> = []

    func attach(_ folder: URL) {
        detach()
        self.folder = folder
    }

    func detach() {
        folder = nil
        known = [:]
        dates = [:]
        wanted = []
        counting = []
    }

    /// Counts these files off the main thread, batched per turn of the run loop. One counted already is counted again only when its date changed.
    func count(_ paths: [String]) {
        guard folder != nil else { return }
        let fresh = paths.filter { !counting.contains($0) }
        guard !fresh.isEmpty else { return }
        let first = wanted.isEmpty
        wanted.formUnion(fresh)
        if first { Task { [weak self] in self?.countWanted() } }
    }

    private func countWanted() {
        guard let folder, !wanted.isEmpty else { return }
        let batch = Array(wanted)
        wanted = []
        counting.formUnion(batch)
        let dates = dates
        Task { [weak self] in
            let counted = await Task.detached(priority: .utility) { () -> [(String, Date?, Int?)] in
                batch.compactMap { path in
                    let url = folder.appending(path: path)
                    let date = FileContent.modified(url)  // before counting: a write meanwhile is then counted next time
                    if let last = dates[path], last == date { return nil }
                    return (path, date, FileContent.lineCount(url))
                }
            }.value
            guard let self, self.folder == folder else { return }
            self.counting.subtract(batch)
            guard !counted.isEmpty else { return }
            for (path, date, lines) in counted {
                self.dates[path] = date
                self.known[path] = lines
            }
            self.generation += 1
        }
    }
}
