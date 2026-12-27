import AppCore
import Foundation
import ReadModel
import TestFixtures
import Testing
@testable import AppUI
import Runners

/// A rewind that restores files has the Session until they're back (ADR 0233). Nothing real is launched.
@MainActor
struct RewindHoldTests {
    /// Restores nothing, and takes until it's let go (or 2 s: a test that's wrong ends too).
    final class Restorer: HarnessFileRestore {
        var began = false, held = true
        var problem: String?
        /// What ran in the Session meanwhile.
        var isRunning: () -> Bool = { false }
        private(set) var ranBeside = false
        func canRestoreFiles(to prompt: String, in transcript: URL) async -> Bool { true }
        func restoreFiles(of id: SessionID, to prompt: String, in folder: URL, services: RunnerServices) async throws {
            began = true
            for _ in 0..<1000 where held {
                if isRunning() { ranBeside = true }
                try await Task.sleep(for: .milliseconds(2))
            }
            if isRunning() { ranBeside = true }
            if let problem { throw HarnessRefusal(reason: problem) }
        }
    }

    let root = FileManager.default.temporaryDirectory.appending(path: "rewind-\(UUID().uuidString)").resolvingSymlinksInPath()
    let model: AppModel
    let headless = ManyLauncher(), terminals = FakeTerminals(), restorer = Restorer()
    let id: SessionID

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                             inMemoryIndex: true, defaults: MemoryDefaults())
        model.harnesses.claude.launcher = headless
        model.harnesses.claude.terminalLauncher = terminals
        model.harnesses.claude.fileRestorer = restorer
        id = model.startNewSession(folder: root)
        model.setDraftHarness(.claudeCode, for: id)
    }

    private func eventually(_ holds: () -> Bool) async throws {
        for _ in 0..<1000 where !holds() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(holds())
    }

    /// The Session has a transcript and an idle process, and its files are being restored.
    private func rewinding(running: Bool = true) async throws -> Task<Bool, Never> {
        if running { _ = try await model.processes.start(id) }
        let request = try rewindRequest()
        let rewind = Task { await model.rewinds.confirm(request, restoreCode: true) }
        try await eventually { restorer.began }
        return rewind
    }

    private func rewindRequest() throws -> RewindRequest {
        let file = try #require(model.transcriptURL(of: id))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: file)
        let model = model, id = id
        restorer.isRunning = { model.isRunning(id) }
        return RewindRequest(session: id, row: .prompt(uuid: "u", offset: 1), promptUUID: "u", anchor: "a", text: "Before", canRestoreCode: true)
    }

    private func end() async {
        await model.services.pool.shutdownAll()
        try? FileManager.default.removeItem(at: root)
    }

    @Test(.timeLimit(.minutes(1))) func aPromptWaitsForTheFilesAndGoesOnFromTheRewind() async throws {
        let rewind = try await rewinding()
        #expect(!model.rewinds.canRewind(id))  // one at a time
        let prompt = Task { await model.prompts.send("Now", to: id) }
        for _ in 0..<50 { await Task.yield() }
        restorer.held = false
        #expect(await rewind.value)
        #expect(await prompt.value)
        #expect(!restorer.ranBeside && headless.launch(id) == .rewind(id, at: "a") && model.pendingRewinds[id] == nil)
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func theTerminalWaitsToo() async throws {
        let rewind = try await rewinding()
        let opening = Task { await model.terminals.open(id) }
        for _ in 0..<50 { await Task.yield() }
        restorer.held = false
        #expect(await rewind.value)
        await opening.value
        #expect(!restorer.ranBeside && model.terminals.isRunning(id))
        #expect(model.pendingRewinds[id] == nil)  // it goes on with the whole conversation (ADR 0059)
        await end()
    }

    /// The prompt was meant for what the rewind would have left, so it isn't sent to what's there instead.
    @Test(.timeLimit(.minutes(1))) func aFailedRestoreLetsGoAndGivesThePromptBack() async throws {
        let rewind = try await rewinding()
        restorer.problem = "No checkpoint."
        let prompt = Task { await model.prompts.send("Now", to: id) }
        for _ in 0..<50 { await Task.yield() }
        restorer.held = false
        #expect(await !rewind.value)
        #expect(await !prompt.value)
        #expect(!restorer.ranBeside && !model.isRunning(id) && model.composer.prefill == "Now" && model.pendingRewinds[id] == nil)
        #expect(model.processStatus?.contains("No checkpoint.") == true)
        #expect(model.rewinds.canRewind(id))
        #expect(await model.prompts.send("Again", to: id))
        await end()
    }

    // MARK: Remote Control

    private func turnOnRemoteControl() async throws -> Task<Void, Never> {
        _ = try await model.processes.start(id)
        let turningOn = Task { await model.remoteControl.set(true, for: id) }  // no answer comes: it ends with the process
        try await eventually { headless.connection(id)?.written.contains { $0.contains("remote_control") } == true }
        return turningOn
    }

    /// It lasts only as long as a process, which the rewind has stopped.
    @Test(.timeLimit(.minutes(1))) func aFailedRestoreTurnsRemoteControlOnAgain() async throws {
        let turningOn = try await turnOnRemoteControl()
        let rewind = try await rewinding(running: false)
        await turningOn.value
        #expect(await !model.rewinds.confirm(try rewindRequest(), restoreCode: true))  // refused: it stopped nothing
        restorer.problem = "No checkpoint."
        restorer.held = false
        #expect(await !rewind.value)
        try await eventually { headless.sessions == [id, id] }
        #expect(!restorer.ranBeside)
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func aFailedRestoreStartsNothingThatDidntRun() async throws {
        let turningOn = try await turnOnRemoteControl()
        await model.runtimes[id]?.runner.shutdown()
        await turningOn.value
        let rewind = try await rewinding(running: false)
        restorer.problem = "No checkpoint."
        restorer.held = false
        #expect(await !rewind.value)
        for _ in 0..<50 { await Task.yield() }
        #expect(headless.sessions == [id] && model.remoteControl.wanted.contains(id))
        await end()
    }

    // MARK: Quitting

    /// Stopped halfway, it leaves some files as they were and others restored, or cut off (cli-facts, "Rewind").
    @Test(.timeLimit(.minutes(1))) func quittingWaitsForTheFiles() async throws {
        let rewind = try await rewinding()
        var hasQuit = false
        let quit = Task {
            await model.prepareToQuit()
            hasQuit = true
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!hasQuit)
        restorer.held = false
        await quit.value
        #expect(await rewind.value)
        await end()
    }

    /// The app allows it only so long (`AppLifecycleDelegate.limit`).
    @Test(.timeLimit(.minutes(1))) func quittingStopsWaitingAtItsLimit() async throws {
        let rewind = try await rewinding()
        let quit = Task { await model.prepareToQuit() }
        try await Task.sleep(for: .milliseconds(50))
        quit.cancel()
        await quit.value
        #expect(model.lifecycle.phase(of: id) == .rewinding)
        restorer.held = false
        _ = await rewind.value
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func noRestoreStartsWhileQuitting() async throws {
        _ = try await model.processes.start(id)
        let request = try rewindRequest()
        await model.prepareToQuit()
        #expect(await !model.rewinds.confirm(request, restoreCode: true))
        #expect(!restorer.began && model.pendingRewinds[id] == nil)
        await end()
    }
}
