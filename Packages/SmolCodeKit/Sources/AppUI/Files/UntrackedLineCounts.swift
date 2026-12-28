import Files
import Foundation

/// How many lines untracked files have, for the Git list's `+N` (ADR 0145): counted for the rows it shows, as a folder can hold thousands.
@MainActor @Observable
final class UntrackedLineCounts {
    /// Nil: binary or too large.
    private(set) var known: [String: Int?] = [:]
    /// Bumped when counts come in (the list's rows on screen show them).
    private(set) var generation = 0

    struct Counted: Sendable { var path: String, date: Date?, lines: Int? }
    /// Counts files of a folder off the main thread, but for those that still have the date given. Tests hold it back.
    typealias Count = @Sendable (_ paths: [String], _ folder: URL, _ dates: [String: Date?]) async -> [Counted]
    @ObservationIgnored private let countFiles: Count

    init(countFiles: @escaping Count = UntrackedLineCounts.countOnDisk) { self.countFiles = countFiles }

    @ObservationIgnored private var folder: URL?
    /// Which showing of the folder this is: the same folder shown again doesn't take a count from before.
    @ObservationIgnored private var attachment = 0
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
        attachment += 1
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
        let dates = dates, attachment = attachment
        Task { [weak self, countFiles] in
            let counted = await countFiles(batch, folder, dates)
            guard let self, self.attachment == attachment else { return }
            self.counting.subtract(batch)
            guard !counted.isEmpty else { return }
            for file in counted {
                self.dates[file.path] = file.date
                self.known[file.path] = file.lines
            }
            self.generation += 1
        }
    }

    private nonisolated static func countOnDisk(_ paths: [String], in folder: URL, unless dates: [String: Date?]) async -> [Counted] {
        await Task.detached(priority: .utility) {
            paths.compactMap { path in
                let url = folder.appending(path: path)
                let date = FileContent.modified(url)  // before counting: a write meanwhile is then counted next time
                if let last = dates[path], last == date { return nil }
                return Counted(path: path, date: date, lines: FileContent.lineCount(url))
            }
        }.value
    }
}
