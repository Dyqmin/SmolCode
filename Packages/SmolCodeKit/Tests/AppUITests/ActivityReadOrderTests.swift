import AppCore
import Foundation
import Runners
import Testing
@testable import AppUI

@MainActor
struct ActivityReadOrderTests {
    @MainActor private final class Reads {
        var started: [CheckedContinuation<[LiveSession], Never>] = []
        func read() async -> [LiveSession] { await withCheckedContinuation { started.append($0) } }
    }

    /// Two reads of the live sessions overlap, and the older one ends last: the Session would stay "Working" for good.
    @Test(.timeLimit(.minutes(1))) func anOlderReadDoesntUndoANewerOne() async throws {
        let reads = Reads(), folder = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func entry(_ status: String) throws -> LiveSession {
            try Data(#"{"pid":\#(getpid()),"sessionId":"s","kind":"interactive","entrypoint":"cli","status":"\#(status)"}"#.utf8)
                .write(to: folder.appending(path: "\(getpid()).json"))
            return try #require(LiveSessionRegistry(directory: folder).entries().first)
        }
        let monitor = ActivityMonitor(registry: LiveSessionRegistry(directory: folder), read: { [reads] _ in await reads.read() })
        let busy = try entry("busy"), idle = try entry("idle")
        monitor.refreshRegistry()
        monitor.refreshRegistry()
        while reads.started.count < 2 { await Task.yield() }
        reads.started[1].resume(returning: [idle])
        for _ in 0..<100 { await Task.yield() }
        reads.started[0].resume(returning: [busy])
        for _ in 0..<100 { await Task.yield() }
        #expect(monitor.live[SessionID("s")] == idle)
        monitor.setReported([], of: .codex)
    }
}
