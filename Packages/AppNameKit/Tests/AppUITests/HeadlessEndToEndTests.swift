import AppCore
import Foundation
import Processes
import ReadModel
import Runners
import Testing
@testable import AppUI

/// Opt-in (`E2E_CWD=<scratch folder>`): one real headless turn through the app's own code path. It costs a
/// Haiku-sized request and creates a real Session in that folder; purge it afterwards with `claude purge`.
@MainActor
struct HeadlessEndToEndTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_CWD"] != nil), .timeLimit(.minutes(3)))
    func oneTurn() async throws {
        let cwd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["E2E_CWD"]!)
        let support = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)

        await model.send("Reply with exactly the word: pong")
        let rt = try #require(model.runtime(for: id))
        var sawInFlight = false
        while rt.lastResult == nil, rt.failure == nil {
            if !rt.inFlight.isEmpty { sawInFlight = true }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(rt.failure == nil, "\(rt.failure ?? "")")
        #expect(rt.lastResult?.isError == false)

        // The JSONL now holds the turn; the in-flight row goes away once its message.id is persisted.
        let transcript = try #require(model.transcript)
        for _ in 0..<40 {
            await transcript.refresh()
            rt.reconcile(with: transcript.rows)
            if rt.inFlight.isEmpty, rt.pendingPrompt == nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let reply = transcript.rows.compactMap { row -> String? in
            guard case .assistant(let blocks, _, _) = transcript.content(for: row) else { return nil }
            return blocks.map { "\($0)" }.joined()
        }.joined()
        print("E2E sawInFlight=\(sawInFlight) rows=\(transcript.rows.count) reply=\(reply.prefix(120)) cost=\(rt.lastResult?.totalCostUSD ?? -1)")
        #expect(reply.lowercased().contains("pong"))
        #expect(rt.inFlight.isEmpty && rt.pendingPrompt == nil)

        await model.services.pool.shutdownAll()
        let leftovers = try await model.services.supervisor.audit { $0 == id }
        #expect(leftovers.isEmpty)
        #expect(!rt.runner.isProcessRunning)
    }
}
