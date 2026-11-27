import AppCore
import Foundation
import ReadModel
import TestFixtures
import Testing
@testable import AppUI

@MainActor
struct TranscriptModelTests {
    private func tempCopy(of url: URL, bytes: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "tm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "s.jsonl")
        try Data(contentsOf: url).prefix(bytes).write(to: out)
        return out
    }

    @Test func overlappingRefreshesDontLoseAppends() async throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let full = try Data(contentsOf: source)
        let copy = try tempCopy(of: source, bytes: full.count / 3)
        let model = TranscriptModel(sessionID: SessionID("x"), fileURL: copy)
        await model.refresh()

        // Append the rest in pieces while refreshes overlap.
        let handle = try FileHandle(forWritingTo: copy)
        var tasks: [Task<Void, Never>] = []
        var offset = full.count / 3
        while offset < full.count {
            let end = min(offset + 700, full.count)
            try handle.seekToEnd()
            try handle.write(contentsOf: full[offset..<end])
            offset = end
            tasks.append(Task { await model.refresh() })
        }
        try handle.close()
        for t in tasks { await t.value }
        await model.refresh()

        var expected = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: source).extendOutline(&expected)
        #expect(model.rows == expected.rows)
        #expect(model.readOffset == UInt64(full.count))
    }

    @Test func rowsDecodeOnDemandAndRewriteRebuilds() async throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoB"]!, session: m.sessions["errors"]!)
        let copy = try tempCopy(of: source, bytes: Int.max)
        let model = TranscriptModel(sessionID: SessionID("y"), fileURL: copy, splitErrors: true)  // debug split
        await model.refresh()
        let failing = try #require(model.rows.first { if case .toolRun(_, true) = $0 { true } else { false } })
        #expect(model.expanded.contains(failing.id))  // errors start expanded
        guard case .toolRun(_, let steps, true) = model.content(for: failing) else { Issue.record("wrong content"); return }
        #expect(steps.first?.result?.contains("STAGING_TOKEN") == true)

        // A shorter file (rewritten) rebuilds the outline from scratch.
        try Data(contentsOf: source).prefix(400).write(to: copy)
        await model.refresh()
        #expect(model.readOffset <= 400)
    }
}

@MainActor
struct ActivityMonitorTests {
    @Test func recentWritesCountAsWorkingThenDecay() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "reg-\(UUID().uuidString)")
        let monitor = ActivityMonitor(registry: .init(directory: dir))
        let id = SessionID("abc")
        #expect(!monitor.isWorking(id))
        monitor.transcriptsChanged([URL(fileURLWithPath: "/p/f/abc.jsonl")])
        #expect(monitor.isWorking(id))
        #expect(!monitor.isWorking(id, now: Date().addingTimeInterval(ActivityMonitor.recentWrite + 1)))
    }
}
