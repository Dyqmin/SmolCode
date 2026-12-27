import AppCore
import Foundation
import Processes
import ReadModel
import Runners
import TestFixtures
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
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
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

/// Opt-in (`E2E_TERMINAL_CWD=<scratch folder>`): opens the interactive TUI for a new Session and switches
/// back. No prompt is sent (no API cost). Purge the folder afterwards with `claude purge`.
@MainActor
struct TerminalSwitchEndToEndTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_TERMINAL_CWD"] != nil), .timeLimit(.minutes(2)))
    func openAndClose() async throws {
        let cwd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["E2E_TERMINAL_CWD"]!)
        var paths = AppPaths.standard
        paths.support = FileManager.default.temporaryDirectory.appending(path: "e2e-term-\(UUID().uuidString)")
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)
        await model.terminals.open(id)
        let runner = try #require(model.terminals[id])
        #expect(runner.isProcessRunning)
        #expect(model.terminals.isShown)
        try await Task.sleep(for: .seconds(2))
        let marked = try await model.services.supervisor.audit { _ in false }  // scope excludes all: just list
        _ = marked
        await model.terminals.close(id)
        #expect(!runner.isProcessRunning)
        #expect(!model.terminals.isShown)
        let leftovers = try await model.services.supervisor.audit { $0 == id }
        #expect(leftovers.isEmpty)
        print("E2E-TERM state=\(runner.currentState)")
    }
}

/// Opt-in (`E2E_APPROVE_CWD=<scratch folder>`): an inline approval and a resume, through the app's code path.
@MainActor
struct ApprovalAndResumeEndToEndTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_APPROVE_CWD"] != nil), .timeLimit(.minutes(4)))
    func approveThenResume() async throws {
        let cwd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["E2E_APPROVE_CWD"]!)
        var paths = AppPaths.standard
        paths.support = FileManager.default.temporaryDirectory.appending(path: "e2e-appr-\(UUID().uuidString)")
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)

        await model.send("Use the Write tool to create note.txt containing exactly: kiwi. No other tools.")
        let rt = try #require(model.runtime(for: id))
        var asked = false
        while rt.lastResult == nil, rt.failure == nil {
            if let p = rt.pendingRequests.first {
                asked = true
                #expect(p.toolName == "Write")
                await rt.respond(p, .allow(p))
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(asked)
        #expect(rt.failure == nil, "\(rt.failure ?? "")")
        let written = try String(contentsOf: cwd.appending(path: "note.txt"), encoding: .utf8)
        #expect(written.contains("kiwi"))

        // Idle process gone (as after the idle timeout); the next prompt must resume the same Session.
        await model.services.pool.shutdownAll()
        #expect(!rt.runner.isProcessRunning)
        let first = rt.lastResult
        await model.send("What word did you write into note.txt? Answer with the word only.")
        while (rt.lastResult == first || rt.isTurnActive), rt.failure == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(rt.lastResult?.result?.lowercased().contains("kiwi") == true, "\(rt.lastResult?.result ?? "")")
        print("E2E-APPROVE result2=\(rt.lastResult?.result ?? "") session=\(rt.lastResult?.sessionID ?? "") id=\(id)")
        #expect(rt.lastResult?.sessionID == id.rawValue)
        await model.services.pool.shutdownAll()
        #expect(try await model.services.supervisor.audit { $0 == id }.isEmpty)
    }
}
