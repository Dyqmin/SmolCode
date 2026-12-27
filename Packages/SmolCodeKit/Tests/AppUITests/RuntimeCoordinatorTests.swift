import AppCore
import Foundation
import Git
@testable import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI
import Processes
import Runners

/// Starting a Session's process (ADR 0232): once, in order, and again after it failed. Nothing real is launched.
@MainActor
struct RuntimeCoordinatorTests {
    private struct Failure: Error {}

    /// Fails until `works`.
    private final class FlakyCodex: CodexLaunching {
        let codex = FakeCodex()
        let works = Mutex(false)
        let tries = Mutex(0)
        func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection {
            tries.withLock { $0 += 1 }
            guard works.withLock({ $0 }) else { throw Failure() }
            return try await codex.launch(session: session, cwd: cwd)
        }
    }

    private func makeModel() throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "runtime-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "codex/sessions"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        return (try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults()), root)
    }

    private func makeRepo(in root: URL) throws -> URL {
        let dir = root.appending(path: "client-app")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "one\n".write(to: dir.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["config", "commit.gpgsign", "false"], ["add", "."], ["commit", "-q", "-m", "one"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", dir.path] + args
            git.standardOutput = FileHandle.nullDevice
            git.standardError = FileHandle.nullDevice
            try git.run()
            git.waitUntilExit()
        }
        return dir
    }

    private func draft(in folder: URL, _ model: AppModel, _ codex: any CodexLaunching) -> SessionID {
        model.harnesses.codex.launcher = codex
        let id = model.startNewSession(folder: folder)
        model.setDraftHarness(.codex, for: id)
        return id
    }

    @Test(.timeLimit(.minutes(1))) func twoStartsAtOnceMakeOneProcessAndOneWorktree() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), repo = try makeRepo(in: root)
        let id = draft(in: repo, model, codex)
        model.drafts.setBranch("main", worktree: true, for: id)
        async let first = model.processes.start(id)
        async let second = model.processes.start(id)
        let (a, b) = try await (first, second)
        #expect(a === b && codex.sessions == [id])
        let made = try FileManager.default.contentsOfDirectory(atPath: repo.appending(path: ".claude/worktrees").path)
        #expect(made.count == 1 && a.cwd.lastPathComponent == made.first)
        await model.services.pool.shutdownAll()
    }

    @Test(.timeLimit(.minutes(1))) func aFailedStartFailsForEveryoneAndCanBeRetried() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FlakyCodex()
        let id = draft(in: root, model, codex)
        let both = [Task { try await model.processes.start(id) }, Task { try await model.processes.start(id) }]
        for start in both { await #expect(throws: (any Error).self) { try await start.value } }
        #expect(codex.tries.withLock { $0 } == 1)
        codex.works.withLock { $0 = true }
        let runtime = try await model.processes.start(id)
        #expect(runtime.runner.isProcessRunning && codex.codex.sessions == [id])
        await model.services.pool.shutdownAll()
    }

    /// Whoever gets the runtime may send at once: by then the index knows the thread and the transcript is the file it writes to. Also when
    /// they ask while the process runs already but the rest isn't done.
    @Test(.timeLimit(.minutes(1))) func theThreadAndTranscriptAreSettledBeforeAPromptGoesOut() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), file = root.appending(path: "codex/sessions/rollout.jsonl")
        try Data().write(to: file)
        codex.startedFile.withLock { $0 = file }
        let id = draft(in: root, model, codex)
        func settled() -> Bool {
            (try? model.store.threadSessions()["thread-\(id.rawValue)"]) == id && model.transcript?.fileURL == file
        }
        async let first = { @MainActor in _ = try await model.processes.start(id); return settled() }()
        while model.runtimes[id]?.runner.isProcessRunning != true { await Task.yield() }
        _ = try await model.processes.start(id)
        #expect(settled())
        #expect(try await first)
        #expect(codex.prompts(id).isEmpty && codex.sessions == [id])
        await model.services.pool.shutdownAll()
    }
}
