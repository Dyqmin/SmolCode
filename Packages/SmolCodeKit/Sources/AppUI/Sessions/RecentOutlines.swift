import Foundation
import ReadModel

/// Only closed transcripts count against the budget. Taking one out also lets it grow
/// without copying the cached builder's arrays on every append.
@MainActor
final class RecentOutlines {
    private struct Entry {
        let url: URL
        let revision: TranscriptFileReader.Revision
        let builder: TranscriptOutlineBuilder
        let bytes: Int
    }

    private var entries: [Entry] = []
    private let budget: Int
    private(set) var bytes = 0

    init(budget: Int = 16 << 20) { self.budget = budget }

    private func remove(_ url: URL) -> Entry? {
        guard let i = entries.firstIndex(where: { $0.url == url }) else { return nil }
        let entry = entries.remove(at: i)
        bytes -= entry.bytes
        return entry
    }

    func insert(_ builder: TranscriptOutlineBuilder, for url: URL, revision: TranscriptFileReader.Revision) {
        _ = remove(url)
        let cost = builder.estimatedBytes
        guard cost <= budget else { return }
        while entries.count >= 8 || bytes + cost > budget {
            bytes -= entries.removeFirst().bytes
        }
        entries.append(Entry(url: url, revision: revision, builder: builder, bytes: cost))
        bytes += cost
    }

    /// Whether the outline kept for `url` has all of it. Else its file grew: the rest has to be read.
    func isCurrent(_ url: URL, revision: TranscriptFileReader.Revision) -> Bool {
        entries.contains { $0.url == url && $0.revision == revision }
    }

    /// The outline kept for `url`, if its file is the same one or only grew since.
    func take(_ url: URL, revision: TranscriptFileReader.Revision, matching options: TranscriptOutlineBuilder) -> TranscriptOutlineBuilder? {
        guard let entry = remove(url), revision.continues(entry.revision),
              entry.builder.includeUnsupported == options.includeUnsupported,
              entry.builder.splitErrors == options.splitErrors else { return nil }
        return entry.builder
    }
}
