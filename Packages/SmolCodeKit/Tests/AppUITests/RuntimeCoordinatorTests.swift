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
/// One test at a time: each git that's held up blocks two of the few threads async work shares, so several would hold everything up.
@MainActor @Suite(.serialized)
struct RuntimeCoordinatorTests {
    private struct Failure: Error {}

    /// Fails until `works`.
    private final class FlakyCodex: CodexLaunching {
        let codex = FakeCodex()
        let works = Mutex(false)
        let tries = Mutex(0)
        /// Takes its time.
        let held = Mutex(false)
        func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection {
            tries.withLock { $0 += 1 }
            for _ in 0..<1000 where held.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }  // a test that's wrong ends too
            guard works.withLock({ $0 }) else { throw Failure() }
            return try await codex.launch(session: session, cwd: cwd)
        }
    }

    private func makeModel(in folder: URL? = nil, inMemory: Bool = true) throws -> (AppModel, URL) {
        let root = folder ?? FileManager.default.temporaryDirectory.appending(path: "runtime-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "codex/sessions"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        return (try AppModel(paths: paths, inMemoryIndex: inMemory, defaults: MemoryDefaults()), root)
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
        let codex = FakeCodex(), repo = try TestRepo.make(in: root)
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
            (try? model.store.threadSessions()[.codex]?["thread-\(id.rawValue)"]) == id && model.transcript?.fileURL == file
        }
        async let first = { @MainActor in _ = try await model.processes.start(id); return settled() }()
        while model.runtimes[id]?.runner.isProcessRunning != true { await Task.yield() }
        _ = try await model.processes.start(id)
        #expect(settled())
        #expect(try await first)
        #expect(codex.prompts(id).isEmpty && codex.sessions == [id])
        await model.services.pool.shutdownAll()
    }

    /// The process runs, but its thread can't be recorded. Nobody gets it: the next try starts anew, and records the thread it gets.
    @Test(.timeLimit(.minutes(1))) func aStartThatFailsAfterTheLaunchLeavesNothing() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), file = root.appending(path: "codex/sessions/rollout.jsonl")
        try Data().write(to: file)
        codex.startedFile.withLock { $0 = file }
        let id = draft(in: root, model, codex), thread = "thread-\(id.rawValue)"
        try await model.store.db.write {
            try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON harness_thread BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        }
        await #expect(throws: (any Error).self) { try await model.processes.start(id) }
        #expect(codex.connection(id)?.terminated == true && !model.isRunning(id) && model.services.pool.runner(for: id) == nil)
        #expect(model.harnesses.codex.threads[thread] == nil && !model.harnesses.codex.canRewind(id) && model.transcript?.fileURL != file)

        try await model.store.db.write { try $0.execute(sql: "DROP TRIGGER full") }
        #expect(try await model.processes.start(id).runner.isProcessRunning)
        let second = codex.thread(id)
        #expect(try second != thread && model.store.threadSessions() == [.codex: [second: id]] && model.harnesses.codex.threads[second] == id && model.transcript?.fileURL == file)
        // A thread nothing was said in has no file, so it can't be resumed: the second one is new too.
        #expect(codex.sessions == [id, id] && codex.sent(id, "thread/start").count == 1 && codex.sent(id, "thread/resume").isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// Stopped before anything was said: Codex can't resume that thread, so the Session gets a new one, and nothing names the old one.
    @Test(.timeLimit(.minutes(1))) func aSessionStoppedBeforeItsFirstTurnStartsANewThread() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), id = draft(in: root, model, codex)
        codex.startedFile.withLock { $0 = root.appending(path: "codex/sessions/rollout-first.jsonl") }  // never made
        _ = try await model.processes.start(id)
        let first = codex.thread(id)
        #expect(await model.processes.stopIfIdle(id))
        codex.startedFile.withLock { $0 = root.appending(path: "codex/sessions/rollout-second.jsonl") }
        #expect(await model.send("Hello"), "\(model.processStatus ?? "")")
        let second = codex.thread(id)
        #expect(second != first && codex.sent(id, "thread/resume").isEmpty && codex.prompts(id) == ["Hello"])
        #expect(try model.store.threadSessions() == [.codex: [second: id]])
        #expect(model.harnesses.codex.threads == [second: id] && model.harnesses.codex.sessions[id]?.threadID == second)
        #expect(model.transcript?.fileURL.lastPathComponent == "rollout-second.jsonl")
        // Something was said in this one.
        codex.endTurn(id)
        for _ in 0..<1000 where model.runtimes[id]?.runner.currentState != .idle { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await model.processes.stopIfIdle(id))
        _ = try await model.processes.start(id)
        #expect(codex.sent(id, "thread/resume").first?["threadId"]?.stringValue == second && codex.thread(id) == second)
        await model.services.pool.shutdownAll()
    }

    /// The app was quit before anything was said: the index still names the thread, which has no file.
    @Test(.timeLimit(.minutes(1))) func aThreadNothingWasSaidInIsntResumedAfterARestart() async throws {
        let (first, root) = try makeModel(inMemory: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), id = draft(in: root, first, codex)
        _ = try await first.processes.start(id)
        let old = codex.thread(id)
        await first.services.pool.shutdownAll()

        let (model, _) = try makeModel(in: root, inMemory: false)
        model.harnesses.codex.launcher = codex
        #expect(model.harnesses.codex.threads == [old: id])
        model.select(id)
        #expect(model.selectedSessionID == nil)  // no transcript: there's no Session to go on with
        // Whatever still starts it gets a new thread.
        model.drafts.begin(id, folder: root, section: nil)
        model.harnesses.begin(id, with: .codex)
        _ = try await model.processes.start(id)
        #expect(codex.sent(id, "thread/resume").isEmpty && codex.thread(id) != old)
        #expect(try model.store.threadSessions() == [.codex: [codex.thread(id): id]] && model.harnesses.codex.threads == [codex.thread(id): id])
        await model.services.pool.shutdownAll()
    }

    // MARK: What happens meanwhile

    /// Git takes its time with a worktree (its hook waits), and another agent is picked: that one starts.
    @Test(.timeLimit(.minutes(1))) func theAgentPickedWhileGitWorksIsTheOneThatStarts() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), claude = InMemoryLauncher(), repo = try TestRepo.make(in: root)
        let git = try TestRepo.holdCheckouts(in: repo)
        let id = draft(in: repo, model, codex)
        model.harnesses.claude.launcher = claude
        model.drafts.setBranch("main", worktree: true, for: id)
        let start = Task { try await model.processes.start(id) }
        try await git.isReached()
        #expect(model.canPickHarness(id))
        model.setDraftHarness(.claudeCode, for: id)
        try git.letGo()
        let runtime = try await start.value
        #expect(runtime.claude != nil && claude.launched.count == 1 && codex.sessions.isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// The process of a start may run already, without its prompt: it's neither stopped as an idle one, nor taken over.
    @Test(.timeLimit(.minutes(1))) func aStartIsntCutShort() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), id = draft(in: root, model, codex)
        let start = Task { try await model.processes.start(id) }
        while !model.processes.isStarting(id) { await Task.yield() }
        // As a login that ends now asks: "no" has the next message start it again.
        #expect(await !model.processes.stopIfIdle(id))
        #expect(!model.rewinds.canRewind(id))
        let runtime = try await start.value
        #expect(runtime.runner.isProcessRunning && codex.sessions == [id])
        #expect(await model.processes.stopIfIdle(id))
        #expect(!runtime.runner.isProcessRunning)
        await model.services.pool.shutdownAll()
    }

    /// A prompt that comes while the idle process is being stopped goes to a new one, not to the one that ends.
    @Test(.timeLimit(.minutes(1))) func aStartWaitsForAStopToEnd() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), id = draft(in: root, model, codex)
        let runner = try await model.processes.start(id).runner
        let stop = Task { await model.processes.stopIfIdle(id) }
        while !runner.wasShutDown { await Task.yield() }
        #expect(runner.isProcessRunning)
        _ = try await model.processes.start(id)
        #expect(await stop.value)
        #expect(runner.isProcessRunning && codex.sessions == [id, id] && model.services.pool.runner(for: id) === runner)
        await model.services.pool.shutdownAll()
    }

    /// The goal is edited, or another one set, while its process starts: the agent gets the one that's shown.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aGoalChangedWhileItStartsIsTheOneWorkedOn(edited: Bool) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FlakyCodex(), id = draft(in: root, model, codex)
        codex.held.withLock { $0 = true }
        codex.works.withLock { $0 = true }
        let first = Task { await model.goalWork.command("Old", in: id) }
        for _ in 0..<1000 where codex.tries.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(2)) }
        if edited { await model.goalWork.edit("New", of: id) } else { await model.goalWork.command("New", in: id) }
        codex.held.withLock { $0 = false }
        await first.value
        let set = codex.codex.sent(id, "thread/goal/set").compactMap { $0["objective"]?.stringValue }
        #expect(set == ["New"] && model.goals[id]?.objective == "New" && model.goals[id]?.state == .running)
        await model.services.pool.shutdownAll()
    }

    /// Two messages sent while the process starts: both show as waiting, and go out as they were written.
    @Test(.timeLimit(.minutes(1))) func promptsSentWhileASessionStartsKeepTheirOrder() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FlakyCodex(), id = draft(in: root, model, codex), texts = ["one", "two", "three"]
        codex.held.withLock { $0 = true }
        codex.works.withLock { $0 = true }
        var sends: [Task<Bool, Never>] = []
        for text in texts {
            sends.append(Task { await model.prompts.send(text, to: id) })
            for _ in 0..<20 { await Task.yield() }
        }
        codex.held.withLock { $0 = false }
        for send in sends { #expect(await send.value) }
        let sent = (codex.codex.connection(id)?.written ?? []).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            .compactMap { $0["params"]?["input"]?.arrayValue?.last?["text"]?.stringValue }
        #expect(sent == texts)
        #expect(model.runtime(for: id)?.pendingPrompts.map(\.text) == texts)
        #expect(model.prompts.starting[id] == nil)
        await model.services.pool.shutdownAll()
    }

    /// The app quits while a process is on its way: it's stopped once it's there, before the app is gone, and nothing starts after it.
    @Test(.timeLimit(.minutes(1))) func quittingStopsAStartOnItsWay() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FlakyCodex(), id = draft(in: root, model, codex), late = draft(in: root, model, codex)
        codex.held.withLock { $0 = true }
        codex.works.withLock { $0 = true }
        let start = Task { try await model.processes.start(id) }
        for _ in 0..<1000 where codex.tries.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(2)) }
        let quit = Task { await model.prepareToQuit() }
        for _ in 0..<50 { await Task.yield() }
        codex.held.withLock { $0 = false }
        await quit.value
        #expect(codex.codex.connection(id)?.terminated == true && !model.isRunning(id))
        await #expect(throws: (any Error).self) { try await start.value }
        await #expect(throws: (any Error).self) { try await model.processes.start(late) }
        #expect(codex.codex.sessions == [id])
    }

    // MARK: One checkout, several Sessions

    /// Neither runs yet, so nothing but the first one's start holds the folder. The second names it by another path.
    @Test(.timeLimit(.minutes(1))) func twoDraftsDontSwitchOneCheckout() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), repo = try TestRepo.make(in: root, branches: ["a", "b"]), link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        let git = try TestRepo.holdCheckouts(in: repo)
        let first = draft(in: repo, model, codex), second = draft(in: link, model, codex), third = draft(in: repo, model, codex)
        model.drafts.setBranch("a", worktree: false, for: first)
        model.drafts.setBranch("b", worktree: false, for: second)
        model.drafts.setBranch("b", worktree: true, for: third)
        let start = Task { try await model.processes.start(first) }
        try await git.isReached()
        await #expect(throws: DraftCheckoutError.self) { try await model.processes.start(second) }
        #expect(model.drafts[second] != nil)
        // A worktree is a checkout of its own.
        try git.letGo()
        _ = try await model.processes.start(third)
        _ = try await start.value
        #expect(TestRepo.branch(of: repo) == "a" && codex.sessions.sorted { $0.rawValue < $1.rawValue } == [first, third].sorted { $0.rawValue < $1.rawValue })
        await model.services.pool.shutdownAll()
    }

    /// One that keeps the branch that's checked out counts too, from its start on.
    @Test(.timeLimit(.minutes(1))) func aCheckoutIsHeldUntilTheStartIsOver() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FlakyCodex(), repo = try TestRepo.make(in: root, branches: ["b"])
        let first = draft(in: repo, model, codex), second = draft(in: repo, model, codex)
        model.drafts.setBranch("b", worktree: false, for: second)
        codex.held.withLock { $0 = true }
        let start = Task { try await model.processes.start(first) }
        while codex.tries.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(2)) }
        await #expect(throws: DraftCheckoutError.self) { try await model.processes.start(second) }
        #expect(TestRepo.branch(of: repo) == "main")
        // The first one fails: the folder is free again.
        codex.held.withLock { $0 = false }
        await #expect(throws: Failure.self) { try await start.value }
        codex.works.withLock { $0 = true }
        _ = try await model.processes.start(second)
        #expect(TestRepo.branch(of: repo) == "b" && codex.codex.sessions == [second])
        await model.services.pool.shutdownAll()
    }

    // MARK: Another choice while git switches the branch

    /// The Session goes on in the folder picked last, on the branch picked there, and the first folder is as it was.
    @Test(.timeLimit(.minutes(1))) func aFolderPickedDuringTheSwitchGivesTheOldOneItsBranchBack() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), old = try TestRepo.make(in: root.appending(path: "old"), branches: ["a"])
        let new = try TestRepo.make(in: root.appending(path: "new"), branches: ["b"])
        let git = try TestRepo.holdCheckouts(in: old), id = draft(in: old, model, codex)
        model.drafts.setBranch("a", worktree: false, for: id)
        let start = Task { try await model.processes.start(id) }
        try await git.isReached()
        model.setDraftFolder(new, for: id)
        model.drafts.setBranch("b", worktree: false, for: id)
        try git.letGo()
        #expect(try await start.value.cwd == new)
        #expect(TestRepo.branch(of: old) == "main" && TestRepo.branch(of: new) == "b" && model.processStatus == nil)
        await model.services.pool.shutdownAll()
    }

    /// Changed since, the folder stays as it is, and the user is told.
    @Test(.timeLimit(.minutes(1))) func aSwitchIsntUndoneOverChanges() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), old = try TestRepo.make(in: root.appending(path: "old"), branches: ["a"]), new = root.appending(path: "codex")
        let git = try TestRepo.holdCheckouts(in: old), id = draft(in: old, model, codex)
        model.drafts.setBranch("a", worktree: false, for: id)
        let start = Task { try await model.processes.start(id) }
        try await git.isReached()
        try "mine\n".write(to: old.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        model.setDraftFolder(new, for: id)
        try git.letGo()
        #expect(try await start.value.cwd == new)
        #expect(try TestRepo.branch(of: old) == "a" && String(contentsOf: old.appending(path: "a.txt"), encoding: .utf8) == "mine\n")
        // It started, and other problems come and go: this stays until it's closed.
        let notice = "client-app remains on a. Couldn't switch back to main because it has uncommitted changes."
        model.forgetFailedStart()
        model.processStatus = "Couldn't do something else"
        #expect(model.draftCheckout.notices == [notice])
        model.draftCheckout.dismiss(notice)
        #expect(model.draftCheckout.notices.isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// The same folder, another branch: also the one it was on.
    @Test(.timeLimit(.minutes(1)), arguments: ["main", "a", "b"]) func theBranchPickedDuringTheSwitchIsTheOne(picked: String) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), repo = try TestRepo.make(in: root, branches: ["a", "b"])
        let git = try TestRepo.holdCheckouts(in: repo), id = draft(in: repo, model, codex)
        model.drafts.setBranch("a", worktree: false, for: id)
        let start = Task { try await model.processes.start(id) }
        try await git.isReached()
        model.drafts.setBranch(picked, worktree: false, for: id)
        try git.letGo()
        _ = try await start.value
        #expect(TestRepo.branch(of: repo) == picked)
        await model.services.pool.shutdownAll()
    }

    /// No branch was checked out: that commit is, again.
    @Test(.timeLimit(.minutes(1))) func aDetachedFolderIsDetachedAgain() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex(), repo = try TestRepo.make(in: root, branches: ["a"]), checkout = try #require(GitRepo.find(containing: repo))
        let commit = try String(contentsOf: repo.appending(path: ".git/refs/heads/main"), encoding: .utf8).trimmingCharacters(in: .newlines)
        try await checkout.detach(at: commit)
        let git = try TestRepo.holdCheckouts(in: repo), id = draft(in: repo, model, codex)
        model.drafts.setBranch("a", worktree: false, for: id)
        let start = Task { try await model.processes.start(id) }
        try await git.isReached()
        model.setDraftFolder(nil, for: id)
        try git.letGo()
        _ = try await start.value
        #expect(checkout.currentBranch == nil && checkout.head == commit)
        await model.services.pool.shutdownAll()
    }
}
