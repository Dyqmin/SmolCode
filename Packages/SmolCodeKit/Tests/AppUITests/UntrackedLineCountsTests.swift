import Foundation
import Testing
@testable import AppUI

@MainActor
struct UntrackedLineCountsTests {
    /// Each count waits until the test ends it.
    @MainActor private final class Runs {
        private(set) var started: [(paths: [String], end: CheckedContinuation<[UntrackedLineCounts.Counted], Never>)] = []
        func count(_ paths: [String]) async -> [UntrackedLineCounts.Counted] { await withCheckedContinuation { started.append((paths, $0)) } }
        func end(_ i: Int, lines: Int) {
            started[i].end.resume(returning: started[i].paths.map { .init(path: $0, date: Date(timeIntervalSince1970: Double(lines)), lines: lines) })
        }
    }

    private func settle(_ done: () -> Bool = { false }) async { for _ in 0..<200 where !done() { await Task.yield() } }

    /// The folder left and shown again is the same folder, but not the same list.
    @Test(.timeLimit(.minutes(1))) func aCountFromBeforeTheFolderWasLeftIsIgnored() async throws {
        let runs = Runs(), folder = URL(fileURLWithPath: "/r")
        let counts = UntrackedLineCounts(countFiles: { [runs] paths, _, _ in await runs.count(paths) })
        counts.attach(folder)
        counts.count(["a.ts"])
        await settle { runs.started.count == 1 }
        try #require(runs.started.count == 1)
        counts.detach()
        counts.attach(folder)
        counts.count(["a.ts"])
        await settle { runs.started.count == 2 }
        try #require(runs.started.count == 2)

        runs.end(0, lines: 1)
        await settle()
        #expect(counts.known.isEmpty && counts.generation == 0)
        // The new count is still under way: asking again starts no other.
        counts.count(["a.ts"])
        await settle()
        #expect(runs.started.count == 2)
        runs.end(1, lines: 2)
        await settle { counts.generation == 1 }
        #expect(counts.known["a.ts"] == 2)
        for i in runs.started.indices.dropFirst(2) { runs.end(i, lines: 3) }
    }
}
