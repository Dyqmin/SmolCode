import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI
import Processes
import ReadModel
import Runners

/// Codex Sessions in the app (ADR 0213). Nothing is launched.
@MainActor
struct CodexSessionTests {
    private func makeModel() throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-app-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "codex/sessions/2026/12/26"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        return (try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults()), root)
    }

    @Test func theHarnessIsPickedBeforeTheFirstPromptAndRemembered() throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = model.startNewSession(folder: root)
        #expect(model.harness(of: first) == .claudeCode)
        model.setDraftHarness(.codex, for: first)
        #expect(model.harness(of: first) == .codex && model.canPickHarness(first))
        let second = model.startNewSession(folder: root)
        #expect(model.harness(of: second) == .codex)
        model.setDraftHarness(.claudeCode, for: second)
        #expect(model.harness(of: second) == .claudeCode)
        // Fixed once the first prompt is on its way.
        model.commitDraft(first)
        model.setDraftHarness(.claudeCode, for: first)
        #expect(model.harness(of: first) == .codex && !model.canPickHarness(first))
    }

    /// Run elsewhere (ADR 0231): its turn is open and a process has its lock file, however quiet its transcript is.
    @Test(.timeLimit(.minutes(1))) func aSessionElsewhereWorksWhileItsTurnIsOpen() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = "01a2b230-4836-7410-99df-429e538d9977", id = SessionID(thread), home = root.appending(path: "codex")
        let file = home.appending(path: "sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl")
        let locks = home.appending(path: "thread-writer-locks"), lock = locks.appending(path: thread + ".lock")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        try Data().write(to: lock)
        let now = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        try Data("""
        {"timestamp":"\(now)","type":"session_meta","payload":{"id":"\(thread)","cwd":"/tmp","source":"cli"}}
        {"timestamp":"\(now)","type":"event_msg","payload":{"type":"task_started","turn_id":"t"}}

        """.utf8).write(to: file)
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        holder.arguments = ["-f", lock.path]
        holder.standardOutput = FileHandle.nullDevice
        try holder.run()
        defer { holder.terminate() }
        while !ProcessTable.holders(of: lock).contains(holder.processIdentifier) { try await Task.sleep(for: .milliseconds(20)) }

        #expect(model.harnesses.sessionID(workingIn: file) == nil)  // its writes alone aren't work
        model.watchTranscripts()
        while !model.activity.isWorking(id) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.attention.state(of: id) == .working && model.attention.candidates.contains(id))
        kill(holder.processIdentifier, SIGKILL)
        while model.activity.isWorking(id) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.attention.state(of: id) == .doneUnreviewed)
    }

    /// Indexed, but neither opened nor started since launch.
    @Test func anUnopenedSessionsHarnessComesFromTheIndex() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = CodexIndexSample.thread, id = SessionID(thread)
        #expect(model.harness(of: id) == .claudeCode)  // unknown, and not remembered
        let meta = #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"\#(root.path)","source":"vscode"}}"# + "\n"
        try meta.write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        #expect(model.harness(of: id) == .codex && model.harness(of: id) == .codex && model.agentName(id) == "Codex")
        #expect(model.harnesses.codex.sessions[id] == nil)
    }

    /// The window is the file's own, never assumed, and there's no breakdown to click for.
    @Test func theContextBarReadsTheFile() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = CodexIndexSample.thread, id = SessionID(thread)
        let lines = [#"{"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"\#(root.path)","source":"vscode"}}"#,
                     #"{"timestamp":"2026-12-26T10:00:01.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":90000,"total_tokens":95000},"model_context_window":475000}}}"#]
        try (lines.joined(separator: "\n") + "\n").write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        model.select(id)
        for _ in 0..<100 where model.contextUsage == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.contextUsage == ContextUsage(tokens: 95_000, window: 475_000))
        #expect(!model.hasContextReport(id) && model.selectedCacheWarmth == nil)
    }

    /// What Codex lacks is left out or refused in words, and comes back when the draft's agent changes (ADR 0222).
    @Test func whatAHarnessLacksIsLeftOut() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = model.startNewSession(folder: root)
        #expect(model.hasTerminal(id) && model.has(.changesModeDuringTurn, id) && model.driver(of: id).fileRestore != nil && model.connectorFolder(of: id) != nil)
        model.setDraftHarness(.codex, for: id)
        #expect(!model.hasTerminal(id) && !model.has(.changesModeDuringTurn, id) && model.connectorFolder(of: id) != nil)
        await model.terminals.open(id)
        #expect(model.processStatus == "Couldn't open the terminal: not available for Codex yet." && model.drafts[id] != nil)
        #expect(!model.hasTerminal(nil) && model.commands(of: nil) == nil)
        model.setDraftHarness(.claudeCode, for: id)
        #expect(model.hasTerminal(id))
    }

    @Test func codexPicksAreItsOwnAndBypassStaysInItsSession() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.setMode(.acceptEdits, for: model.startNewSession(folder: root))
        let first = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: first)
        #expect(model.currentMode(first) == .manual)
        #expect(model.harnesses.codex.turnSettings(first) == CodexTurnSettings())
        await model.cycleMode(for: first)
        #expect(model.currentMode(first) == .auto)
        await model.cycleMode(for: first)
        #expect(model.currentMode(first) == .plan)
        await model.cycleMode(for: first)
        #expect(model.currentMode(first) == .manual)  // never into Bypass
        await model.setMode(.auto, for: first)
        await model.setMode(.bypass, for: first)
        #expect(model.harnesses.codex.turnSettings(first).mode == .bypass)
        let second = model.startNewSession(folder: root)
        #expect(model.currentMode(second) == .auto)
        model.setDraftHarness(.claudeCode, for: second)
        #expect(model.currentMode(second) == .acceptEdits)
    }

    /// Each driver keeps its own picks: trying the other agent in a draft loses nothing, nor does a restart (ADR 0222).
    @Test func picksSurviveSwitchingTheAgentAndARestart() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "picks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "codex"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        let defaults = MemoryDefaults()
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: defaults)
        let id = model.startNewSession(folder: root)
        await model.switchModel(to: "haiku")
        await model.setMode(.acceptEdits, for: id)
        await model.harnesses.claude.setEffort(.low, for: id)
        model.setDraftHarness(.codex, for: id)
        await model.setMode(.auto, for: id)
        model.harnesses.codex.pick(for: id) { $0.model = "big"; $0.effort = "high" }
        // What another Session picks meanwhile isn't this one's.
        await model.harnesses.claude.pickModel("opus", for: SessionID("another"))
        await model.harnesses.claude.setEffort(.max, for: SessionID("another"))
        model.setDraftHarness(.claudeCode, for: id)
        #expect(model.harnesses.claude.draftModels[id] == "haiku" && model.currentMode(id) == .acceptEdits && model.modelMenu(id).effort?.id == "low")
        model.commitDraft(id)

        let next = try AppModel(paths: paths, inMemoryIndex: true, defaults: defaults)
        #expect(next.harnesses.claude.sessionModel(id) == "haiku" && next.harnesses.claude.mode(of: id) == .acceptEdits && next.harnesses.claude.effort(of: id)?.id == "low")
        #expect(next.harnesses.codex.turnSettings(id) == CodexTurnSettings(mode: .auto, model: "big", effort: "high"))
    }

    @Test func anEffortTheModelLacksFallsBackToItsDefault() throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        func offered(_ id: String, _ efforts: [String]) -> CodexCatalog.Model {
            .init(id: id, name: id.uppercased(), summary: "", efforts: efforts.map { .init(id: $0, summary: "") }, defaultEffort: "low")
        }
        model.harnesses.codex.store(CodexCatalog(models: [offered("big", ["low", "ultra"]), offered("small", ["low", "high"])],
                                             configModel: "small", configEffort: "high"))
        let id = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: id)
        #expect(model.currentModelName(id) == "SMALL" && model.harnesses.codex.effort(of: id)?.id == "high")
        #expect(model.harnesses.codex.turnSettings(id).model == nil)  // shown, but left to Codex's config
        model.harnesses.codex.pick(for: id) { $0.model = "big"; $0.effort = "ultra" }
        #expect(model.harnesses.codex.turnSettings(id) == CodexTurnSettings(model: "big", effort: "ultra"))
        #expect(model.harnesses.codex.effort(of: id)?.name == "Ultra")
        let menu = model.modelMenu(id)
        #expect(menu.main.filter(\.isCurrent).map(\.id) == ["big"] && menu.efforts.map(\.name) == ["Low", "Ultra"])
        #expect(menu.effort?.id == "ultra")
        model.harnesses.codex.pick(for: id) { $0.model = "small" }
        #expect(model.harnesses.codex.turnSettings(id).effort == "low")
    }

    @Test func anIndexedCodexSessionOpensAndRunsWithCodex() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let thread = CodexIndexSample.thread
        try CodexIndexSample.text.write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"),
                                        atomically: true, encoding: .utf8)
        try model.store.noteThread(thread, of: SessionID("ours"), harness: .codex)
        await model.indexInBackground()
        let id = SessionID("ours")
        #expect(model.harness(of: id) == .codex)
        model.select(id)
        #expect(model.harness(of: id) == .codex)
        #expect(model.harnesses.codex.sessions[id]?.threadID == thread)
        #expect(model.transcript?.sessionID == id)
        #expect(model.canFork(id) && model.rewinds.canRewind(id) && !model.remoteControl.isAvailable(id) && model.sideChats.canStart)
        #expect(model.connectorFolder(of: id) != nil)
        // Whoever starts it, it's Codex that runs, on the thread the index knows.
        let codex = FakeCodex(), claude = InMemoryLauncher()
        model.harnesses.codex.launcher = codex
        model.harnesses.claude.launcher = claude
        let runtime = try await model.processes.start(id)
        #expect(runtime.runner is CodexRunner && codex.sessions == [id] && claude.launched.isEmpty)
        #expect(codex.sent(id, "thread/resume").first?["threadId"] == .string(thread))
        await model.showContextReport()
        #expect(model.processStatus == "Couldn't read the context: not available for Codex yet.")
        await model.services.pool.shutdownAll()
    }

    private struct FailingLauncher: HeadlessLaunching, CodexLaunching {
        struct Failure: Error {}
        func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection { throw Failure() }
        func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection { throw Failure() }
    }

    /// One way to send, whichever the harness: a prompt that couldn't be sent goes back to the composer (ADR 0222).
    @Test(arguments: Harness.allCases) func aPromptThatCouldntBeSentComesBack(_ harness: Harness) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        model.harnesses.claude.launcher = FailingLauncher()
        model.harnesses.codex.launcher = FailingLauncher()
        let id = model.startNewSession(folder: root)
        model.setDraftHarness(harness, for: id)
        await model.send("Hello")
        #expect(model.composer.prefill == "Hello" && model.prompts.starting[id] == nil && model.transcript?.promptSent == false)
        #expect(model.processStatus?.hasPrefix("Couldn't start \(harness.agentName): ") == true)
    }

    /// Two turns; the second has a message sent while it ran.
    private func forkable() async throws -> (AppModel, FakeCodex, SessionID, URL) {
        let (model, root) = try makeModel()
        let codex = FakeCodex(), thread = CodexIndexSample.thread, id = SessionID(thread)
        model.harnesses.codex.launcher = codex
        func event(_ json: String) -> String { #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"event_msg","payload":\#(json)}"# + "\n" }
        func item(_ turn: String, _ type: String, _ item: String, _ text: String) -> String {
            event(#"{"type":"item_completed","thread_id":"\#(thread)","turn_id":"\#(turn)","item":{"type":"\#(type)","id":"\#(item)","content":[{"type":"text","text":"\#(text)"}]}}"#)
        }
        let first = item("t1", "UserMessage", "p1", "One") + item("t1", "AgentMessage", "m1", "First") + event(#"{"type":"task_complete","turn_id":"t1"}"#)
        let second = item("t2", "UserMessage", "p2", "Two") + item("t2", "AgentMessage", "m2", "Second") + item("t2", "UserMessage", "p3", "Three")
            + item("t2", "AgentMessage", "m3", "Third") + event(#"{"type":"task_complete","turn_id":"t2"}"#)
        let meta = #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"\#(root.path)","source":"vscode"}}"# + "\n"
        try (meta + first + second).write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        model.select(id)
        return (model, codex, id, root)
    }

    private func row(_ text: String, _ model: AppModel) throws -> TranscriptRow {
        let t = try #require(model.transcript)
        return try #require(t.rows.first { t.promptText(of: $0) == text })
    }
    private func texts(_ model: AppModel) -> [String] { model.transcript.map { t in t.rows.compactMap(t.promptText(of:)) } ?? [] }
    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done())
    }

    /// Nothing runs until the next prompt; that takes the turns away, and the transcript goes on in the new file (ADR 0059).
    @Test func aRewindWaitsForTheNextPromptAndMovesToTheNewFile() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.transcript?.refresh()
        let old = try #require(model.transcript?.fileURL)
        model.rewinds.ask(id, before: try row("Two", model))
        try await wait { model.rewinds.request != nil }
        let request = try #require(model.rewinds.request)
        #expect(request.anchor == "t2" && !request.canRestoreCode)
        await model.rewinds.confirm(request, restoreCode: false)
        #expect(texts(model) == ["One"] && codex.sessions.isEmpty && model.composer.prefill == "Two")
        model.rewinds.undo(id)
        #expect(texts(model) == ["One", "Two", "Three"])
        await model.rewinds.confirm(request, restoreCode: false)

        // The file Codex makes goes on after the first turn (the meta line, two items and the turn's end).
        let end = try String(contentsOf: old, encoding: .utf8).split(separator: "\n").prefix(4).reduce(0) { $0 + $1.utf8.count + 1 }
        let new = old.deletingLastPathComponent().appending(path: "rollout-2026-12-26T11-00-00-\(id.rawValue)_01a2b2ff-4836-7410-99df-429e538d9977.jsonl")
        try (#"{"timestamp":"2026-12-26T11:00:00.000Z","type":"session_meta","payload":{"id":"\#(id.rawValue)","cwd":"\#(root.path)","source":"vscode","history_base":{"thread_id":"\#(id.rawValue)","end_byte_offset":\#(end)}}}"# + "\n")
            .write(to: new, atomically: true, encoding: .utf8)
        codex.revertedFile.withLock { $0 = new }
        await model.send("Two, but better")
        #expect(codex.sent(id, "thread/revert") == [["threadId": .string("thread-\(id.rawValue)"), "beforeTurnId": "t2"]])
        #expect(codex.prompts(id) == ["Two, but better"] && model.pendingRewinds[id] == nil)
        #expect(model.transcript?.fileURL.lastPathComponent == new.lastPathComponent && texts(model) == ["One"])
        // The index still names the old file for a moment.
        model.harnesses.codex.note(try #require(try model.store.session(id)))
        #expect(model.transcriptURL(of: id)?.lastPathComponent == new.lastPathComponent)
        await model.services.pool.shutdownAll()
    }

    /// Not the first message: side chats and forks are found by it.
    @Test func anEditedMessageReplacesItsTurn() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.transcript?.refresh()
        await model.rewinds.edit(id, prompt: try row("One", model), text: "Uno")
        #expect(codex.sessions.isEmpty && model.pendingRewinds[id] == nil)
        await model.rewinds.edit(id, prompt: try row("Two", model), text: "Zwei")
        #expect(codex.sent(id, "thread/revert").first?["beforeTurnId"] == "t2" && codex.prompts(id) == ["Zwei"])
        #expect(model.processStatus == nil)
        await model.services.pool.shutdownAll()
    }

    /// The user goes to another Session while the message is still being rewound to.
    @Test func anEditIsSentInItsOwnSession() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.transcript?.refresh()
        let two = try row("Two", model)
        let edit = Task { await model.rewinds.edit(id, prompt: two, text: "Zwei") }
        await Task.yield()
        let other = model.startNewSession(folder: root)
        await edit.value
        #expect(codex.prompts(id) == ["Zwei"] && codex.sessions == [id] && model.drafts[other] != nil && model.selectedSessionID == other)
        await model.services.pool.shutdownAll()
    }

    @Test func aRewindsMessageDoesntGoIntoAnotherSessionsComposer() async throws {
        let (model, _, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.transcript?.refresh()
        model.rewinds.ask(id, before: try row("Two", model))
        try await wait { model.rewinds.request != nil }
        let request = try #require(model.rewinds.request)
        _ = try await model.processes.start(id)
        // Its idle process is stopped first.
        let rewind = Task { await model.rewinds.confirm(request, restoreCode: false) }
        await Task.yield()
        model.startNewSession(folder: root)
        #expect(await rewind.value && model.pendingRewinds[id]?.promptText == "Two" && model.composer.prefill == nil)
        // It waits for the user to be back.
        model.select(id)
        #expect(model.composer.prefill == "Two")
        await model.services.pool.shutdownAll()
    }

    /// Codex takes whole turns away, so what was sent during one can't be rewound to: said before the editor opens.
    @Test func aMessageSentDuringATurnCantBeRewoundTo() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.transcript?.refresh()
        var opened = false
        model.rewinds.startEdit(id, prompt: try row("Three", model)) { opened = true }
        try await wait { model.processStatus?.contains("whole turns") == true }
        #expect(!opened)
        await model.rewinds.edit(id, prompt: try row("Three", model), text: "Drei")
        #expect(codex.sessions.isEmpty && model.pendingRewinds[id] == nil)
        model.rewinds.startEdit(id, prompt: try row("Two", model)) { opened = true }
        try await wait { opened }
    }

    @Test func aForkKeepsWholeTurnsAndStartsWithItsFirstPrompt() async throws {
        let (model, codex, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        model.harnesses.codex.pick(for: parent) { $0.mode = .bypass; $0.model = "big"; $0.effort = "high" }
        await model.forks.fork(parent, at: "m1", draft: "Two", images: [])
        let fork = try #require(model.selectedSessionID)
        #expect(fork != parent && model.harness(of: fork) == .codex && codex.sessions.isEmpty && model.composer.prefill == "Two")
        #expect(model.transcript?.preview == .init(parent: parent, through: "m1"))
        #expect(model.currentMode(fork) == .manual)
        await model.transcript?.refresh()
        #expect(model.transcript?.rows.count(where: \.isPromptLike) == 1)

        await model.send("Two, but better")
        let sent = try #require(codex.sent(fork, "thread/fork").first)
        #expect(sent["threadId"]?.stringValue == parent.rawValue && sent["lastTurnId"] == "t1" && sent["dynamicTools"] == nil)
        #expect(codex.sent(fork, "thread/start").isEmpty)
        let turn = try #require(codex.sent(fork, "turn/start").first)
        #expect(turn["threadId"]?.stringValue == "thread-\(fork.rawValue)" && turn["model"] == "big" && turn["effort"] == "high")
        #expect(model.harnesses.codex.sessions[fork]?.threadID == "thread-\(fork.rawValue)")
        #expect(model.transcript?.preview != nil)  // until its own file is read
        await model.services.pool.shutdownAll()
    }

    @Test func aForkOfTheWholeSessionEndsWithItsLastTurn() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.forks.fork(parent, at: nil)
        let fork = try #require(model.selectedSessionID)
        #expect(model.pendingForks[fork]?.point.turn == "t2" && model.transcript?.preview?.through == "m3")
    }

    /// A side chat is a fork as far as the conversation is (no last turn), on the Session's own settings, and isn't filed (ADR 0074).
    @Test func aSideChatForksTheConversationAsItIs() async throws {
        let (model, codex, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        model.harnesses.codex.pick(for: parent) { $0.mode = .auto; $0.model = "big"; $0.effort = "high" }
        await model.sideChats.ask("Why?", from: SideChatDraft(parent: parent, chat: nil))
        let side = try #require(codex.sessions.first)
        #expect(side != parent && model.selectedSessionID == parent && model.sideChats.isSideChat(side) && model.nestedWork.tools(for: side) == nil)
        let fork = try #require(codex.sent(side, "thread/fork").first)
        #expect(fork["threadId"]?.stringValue == parent.rawValue && fork["lastTurnId"] == nil)
        let turn = try #require(codex.sent(side, "turn/start").first)
        #expect(turn["model"] == "big" && turn["effort"] == "high" && turn["approvalsReviewer"] == "auto_review")
        #expect(codex.prompts(side) == [SideChatMarker.reminder + "Why?"])
        #expect(codex.sent(side, "thread/name/set").first?["name"] == "btw: Why?")
        #expect(model.sideChats.items.map(\.question) == ["Why?"] && model.sideChats.openID == side)
        #expect(try model.store.assignment(of: side) == nil)
        await model.services.pool.shutdownAll()
    }

    /// One that couldn't start is asked again in its tab: that's still its first message, which makes it a side chat and names it.
    @Test func aSideChatThatDidntStartIsAskedAgain() async throws {
        let (model, codex, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        codex.errors.withLock { $0["thread/fork"] = "No." }
        await model.sideChats.ask("Why?", from: SideChatDraft(parent: parent, chat: nil))
        let side = try #require(model.sideChats.openID)
        #expect(codex.prompts(side).isEmpty && model.processStatus?.hasPrefix("Couldn't start the side chat") == true)
        codex.errors.withLock { $0 = [:] }
        await model.sideChats.ask("Why not?", from: try #require(model.sideChats.field))
        #expect(codex.prompts(side) == [SideChatMarker.reminder + "Why not?"])
        #expect(codex.sent(side, "thread/name/set").first?["name"] == "btw: Why not?")
        #expect(model.sideChats.parents == [side: parent])
        await model.services.pool.shutdownAll()
    }

    /// A question the agent doesn't wait for: the Session needs the user, in the turn and after it, and the answer is a message.
    @Test func aQuestionIsAnsweredWithAMessage() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        func ask(_ item: String) {
            codex.connection(id)?.emit(#"{"method":"item/completed","params":{"threadId":"thread-\#(id.rawValue)","item":{"type":"agentMessage","id":"\#(item)","text":"Color?\n- Red","delivery":"async","questions":[{"title":"Color?","options":["Red"]}]}}}"#)
        }
        await model.send("Go")
        let rt = try #require(model.runtimes[id])
        ask("q1")
        try await wait { rt.question != nil }
        #expect(model.attention.state(of: id) == .needsYou && model.attention.isTurnLive(id))
        var question = try #require(rt.question)
        await model.prompts.respond(question, .answer(question, answers: ["Color?": "Red"]), in: rt)
        #expect(rt.question == nil && codex.sent(id, "turn/steer").first?["input"]?.arrayValue?.last?["text"] == "Red")

        ask("q2")
        try await wait { rt.question != nil }
        codex.endTurn(id)
        try await wait { !rt.isTurnActive }
        #expect(model.attention.state(of: id) == .needsYou && !model.attention.isTurnLive(id))
        question = try #require(rt.question)
        await model.prompts.respond(question, .answer(question, answers: ["Color?": "Red"]), in: rt)
        #expect(rt.question == nil && codex.prompts(id) == ["Go", "Red"])

        // Skipping sends nothing; writing something else closes the card.
        ask("q3")
        try await wait { rt.question != nil }
        question = try #require(rt.question)
        await model.prompts.respond(question, .allow(question), in: rt)
        #expect(rt.question == nil && codex.sent(id, "turn/steer").count == 1)
        ask("q4")
        try await wait { rt.question != nil }
        await model.send("Never mind")
        #expect(rt.question == nil)
        await model.services.pool.shutdownAll()
    }

    /// Codex can't cut a turn in two: the fork would have what the user wrote later.
    @Test func aForkInsideATurnIsRefused() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.forks.fork(parent, at: "m2")
        #expect(model.selectedSessionID == parent && model.processStatus?.contains("between turns") == true)
        await model.forks.fork(parent, at: "m3")
        #expect(model.selectedSessionID != parent)
    }

    /// From the first message there's nothing to keep: a new Session, with the parent's agent and not the one picked last.
    @Test func aForkFromTheFirstMessageIsANewSessionOfTheSameAgent() async throws {
        let (model, _, parent, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(model.harnesses.lastPicked == .claudeCode)
        await model.forks.fork(parent, draft: "One")
        let new = try #require(model.selectedSessionID)
        #expect(new != parent && model.harness(of: new) == .codex && model.drafts[new] != nil && model.harnesses.lastPicked == .claudeCode)
    }

    /// Codex's file doesn't say which branch it works on, so `get_status` looks (ADR 0177). No `origin`: GitHub isn't asked.
    @Test func getStatusNotesTheBranchCheckedOut() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "repo"), thread = CodexIndexSample.thread, id = SessionID(thread)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/feature/x\n".write(to: repo.appending(path: ".git/HEAD"), atomically: true, encoding: .utf8)
        try CodexIndexSample.text.replacing("/Users/test/repo", with: repo.path)
            .write(to: root.appending(path: "codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl"), atomically: true, encoding: .utf8)
        await model.indexInBackground()
        model.select(id)
        #expect(await model.pullRequestReport(id).contains("\"bound\" : false"))
        #expect(try model.store.session(id)?.branchList == ["feature/x"])
    }

    // MARK: Commands

    private func skill(_ name: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: About \(name)\n---\nDo it.\n".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    }

    /// `/` offers each agent's own commands, and a draft's list follows its agent. No process is started for it.
    @Test func eachHarnessHasItsOwnCommands() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        try skill("greet", in: root.appending(path: ".agents/skills/greet"))
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        model.harnesses.readCommands(repos: [root]) { .default($0) }
        let id = model.startNewSession(folder: root)
        func names() -> [String] { model.commands(of: id)?.pickerEntries.map(\.name) ?? [] }
        #expect(names().contains("doctor") && !names().contains("greet"))
        model.setDraftHarness(.codex, for: id)
        try await wait { names().contains("greet") }
        #expect(names() == ["btw", "compact", "goal", "greet", "mcp", "model", "plan", "review"] && codex.sessions.isEmpty)
    }

    /// A branch or a commit only when git knows it; anything else is what the words say.
    @Test(arguments: [("against main", ["type": "baseBranch", "branch": "main"] as JSONValue), ("commit HEAD", ["type": "commit", "sha": "HEAD"] as JSONValue),
                      ("commit messages", ["type": "custom", "instructions": "commit messages"] as JSONValue),
                      ("against main only", ["type": "custom", "instructions": "against main only"] as JSONValue)])
    func aReviewsTargetIsCheckedWithGit(words: String, target: JSONValue) async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        for args in [["init", "-q", "-b", "main"], ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "one"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", root.path] + args
            try git.run()
            git.waitUntilExit()
        }
        await model.sendTyped("/review " + words)
        #expect(codex.sent(id, "review/start").first?["target"] == target)
        codex.connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"thread-\#(id.rawValue)","turn":{"id":"review","status":"completed"}}}"#)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        await model.services.pool.shutdownAll()
    }

    /// The agent hears with the next message what became of the commands it left running; the user doesn't see it (ADR 0225).
    @Test func commandsLeftRunningAreListedAndTheirEndIsToldOnce() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        func item(_ event: String, _ item: String, _ more: String = "") {
            codex.connection(id)?.emit(#"{"method":"item/\#(event)","params":{"threadId":"thread-\#(id.rawValue)","item":{"type":"commandExecution","id":"\#(item)","processId":"\#(item)","command":"/bin/zsh -lc 'npm run \#(item)'"\#(more)}}}"#)
        }
        await model.sendTyped("Start them")
        for name in ["one", "two", "three"] { item("started", name) }
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.runningCommands.count == 3 }
        #expect(model.runtimes[id]?.runner.hasRunningCommands == true && model.attention.state(of: id) != .working)
        item("completed", "one", #","exitCode":1"#)
        try await wait { model.runtimes[id]?.runningCommands.map(\.id) == ["two", "three"] }

        await model.sendTyped("Go on")
        let told = try #require(codex.prompts(id).last)
        #expect(told.hasPrefix("<system-reminder>") && told.hasSuffix("Go on") && told.contains("- `npm run one` ended by itself, exit code 1.") && !told.contains("two"))
        #expect(model.runtimes[id]?.pendingPrompt == "Go on")
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        await model.sendTyped("Again")
        #expect(codex.prompts(id).last == "Again")
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }

        // Quitting ends the rest, noted for the next launch.
        await model.prepareToQuit()
        #expect(model.runtimes[id]?.runningCommands.isEmpty == true)
        let (text, count) = model.commandNotes.adding(to: "Back", for: id)
        #expect(count == 2 && text.contains("- `npm run two` ended together with the process it belonged to.") && text.hasSuffix("Back"))
        #expect(model.commandNotes.adding(to: "/compact", for: id).count == 0)
    }

    /// Codex writes a command the app stopped as failed, with the exit code the signal left.
    @Test func aStoppedCommandIsNoFailure() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.sendTyped("Start it")
        codex.connection(id)?.emit(#"{"method":"item/started","params":{"threadId":"thread-\#(id.rawValue)","item":{"type":"commandExecution","id":"c2","processId":"p2","command":"npm run dev"}}}"#)
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.runningCommands.contains { $0.id == "c2" } == true }
        #expect(!model.commandNotes.wasStopped(command: "c2", in: id))
        Task { await model.processes.stopCommand("c2", in: id) }
        try await wait { model.commandNotes.wasStopped(command: "c2", in: id) }
        #expect(!model.commandNotes.wasStopped(command: "c2", in: SessionID("other")))

        let file = root.appending(path: "rollout-2026-12-26T10-00-00-019a0000-0000-7000-8000-0000000000f1.jsonl")
        func item(_ id: String) -> String {
            #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"event_msg","payload":{"type":"item_completed","turn_id":"t","item":{"type":"CommandExecution","id":"\#(id)","command":["sh","-lc","x"],"status":"failed","exit_code":137,"aggregated_output":"Killed"}}}"# + "\n"
        }
        try Data((item("c2") + item("c3")).utf8).write(to: file)
        let t = TranscriptModel(sessionID: id, fileURL: file)
        t.isStopped = { model.commandNotes.wasStopped(command: $0, in: id) }
        await t.refresh()
        let steps = t.rows.flatMap { row -> [RowContent.StepContent] in if case .toolRun(_, let steps, _) = t.content(for: row) { steps } else { [] } }
        #expect(steps.map(\.stop) == [.stopped, nil] && steps.map(\.isError) == [false, true])
        await model.services.pool.shutdownAll()
    }

    // MARK: Goals (ADR 0226)

    private func goalTurn(_ codex: FakeCodex, _ id: SessionID, _ turn: String, goal: String? = nil, ends: Bool = true) {
        func note(_ method: String, _ params: String) { codex.connection(id)?.emit(#"{"method":"\#(method)","params":{"threadId":"thread-\#(id.rawValue)",\#(params)}}"#) }
        note("turn/started", #""turn":{"id":"\#(turn)"}"#)
        note("item/started", #""item":{"type":"webSearch","id":"w\#(turn)","query":"q"}"#)
        if let goal { note("thread/goal/updated", #""goal":{"objective":"G","status":"\#(goal)"}"#) }
        if ends { note("turn/completed", #""turn":{"id":"\#(turn)","status":"completed"}"#) }
    }

    @Test func aGoalRunsOnUntilItsMet() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.sendTyped("/goal")
        #expect(model.processStatus?.hasPrefix("No goal is set") == true && !model.goalWork.isShown)
        await model.sendTyped("/goal All tests pass")
        #expect(codex.sent(id, "thread/goal/set").last?["objective"] == "All tests pass" && model.processStatus == nil)
        #expect(model.runtimes[id]?.pendingPrompt == "/goal All tests pass")
        for turn in ["g1", "g2"] { goalTurn(codex, id, turn) }
        try await wait { model.goals[id]?.turns == 2 }
        #expect(model.goals[id]?.state == .running && model.attention.state(of: id) == .working)
        // A message joins the work.
        goalTurn(codex, id, "g3", ends: false)
        try await wait { model.goals[id]?.turns == 3 }
        await model.sendTyped("Mind the parser")
        #expect(codex.sent(id, "turn/steer").count == 1 && codex.prompts(id).isEmpty)
        codex.connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"thread-\#(id.rawValue)","turn":{"id":"g3","status":"completed"}}}"#)
        goalTurn(codex, id, "g4", goal: "complete")
        try await wait { model.goals[id]?.state == .met && model.runtimes[id]?.isTurnActive == false }
        try await wait { model.goals.outcomes(of: id).count == 1 }
        let outcome = try #require(model.goals.outcomes(of: id).first)
        #expect(outcome.isMet && outcome.turns == 4 && outcome.anchor > 0 && outcome.text.hasSuffix("reports the goal met"))
        await model.services.pool.shutdownAll()
    }

    /// Stop pauses it, and a message after that is only a message.
    @Test func stopPausesAGoalUntilItsResumed() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.sendTyped("/goal G")
        goalTurn(codex, id, "g1", ends: false)
        try await wait { model.goals[id]?.turns == 1 }
        await model.interrupt()
        try await wait { codex.sent(id, "turn/interrupt").count == 1 }
        #expect(codex.sent(id, "thread/goal/set").last?["status"] == "paused")
        codex.connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"thread-\#(id.rawValue)","turn":{"id":"g1","status":"interrupted"}}}"#)
        try await wait { model.goals[id]?.state == .paused(reason: nil, needsUser: false) && model.runtimes[id]?.isTurnActive == false }
        await model.sendTyped("Why that?")
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        #expect(model.goals[id]?.isOpen == false && codex.sent(id, "thread/goal/set").count == 2)
        // Resumed, it isn't said again.
        await model.goalWork.resume(id)
        #expect(model.goals[id]?.state == .running && codex.sent(id, "thread/goal/clear").count == 1 && model.runtimes[id]?.pendingPrompt == nil)
        await model.services.pool.shutdownAll()
        try await wait { model.goals[id]?.isOpen == false }
        #expect(GoalsModel(defaults: model.defaults)[id]?.objective == "G")
    }

    /// A goal hears at once how a command it left running ended, in its running turn; between turns the note waits for the next (ADR 0225).
    @Test func aRunningGoalHearsHowItsCommandsEnded() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        func item(_ event: String, _ item: String, _ more: String = "") {
            codex.connection(id)?.emit(#"{"method":"item/\#(event)","params":{"threadId":"thread-\#(id.rawValue)","item":{"type":"commandExecution","id":"\#(item)","processId":"\#(item)","command":"/bin/zsh -lc 'npm run \#(item)'"\#(more)}}}"#)
        }
        func told() -> [String] { codex.sent(id, "turn/steer").compactMap { $0["input"]?.arrayValue?.first?["text"]?.stringValue } }
        await model.sendTyped("Start them")
        for name in ["one", "two"] { item("started", name) }
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.runningCommands.count == 2 && model.runtimes[id]?.isTurnActive == false }
        await model.sendTyped("/goal G")
        goalTurn(codex, id, "g1", ends: false)
        try await wait { model.goals[id]?.turns == 1 }
        item("completed", "one", #","exitCode":1"#)
        try await wait { told().count == 1 }
        #expect(told()[0].hasPrefix("<system-reminder>") && told()[0].contains("- `npm run one` ended by itself, exit code 1."))
        #expect(codex.sent(id, "turn/start").count == 1)

        codex.connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"thread-\#(id.rawValue)","turn":{"id":"g1","status":"completed"}}}"#)
        item("completed", "two", #","exitCode":0"#)
        try await wait { model.runtimes[id]?.runningCommands.isEmpty == true }
        #expect(told().count == 1)
        goalTurn(codex, id, "g2", ends: false)
        try await wait { told().count == 2 }
        #expect(told()[1].contains("npm run two") && !told()[1].contains("npm run one"))
        try await wait { model.commandNotes.adding(to: "Hi", for: id).count == 0 }  // once Codex has answered
        #expect(codex.sent(id, "turn/start").count == 1 && told().count == 2)
        await model.services.pool.shutdownAll()
    }

    @Test func aGoalWaitsForTheTurnAndPausesAtItsLimit() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.sendTyped("First this")
        await model.sendTyped("/goal G")
        #expect(model.goals[id]?.state == .waiting && codex.sent(id, "thread/goal/set").isEmpty)
        #expect(model.goals[id]?.limit == nil)  // only when the user picks one
        model.goalWork.limit(id, to: 0.05)
        codex.endTurn(id)
        try await wait { codex.sent(id, "thread/goal/set").last?["status"] == "paused" }
        codex.connection(id)?.emit(#"{"method":"thread/goal/updated","params":{"threadId":"thread-\#(id.rawValue)","goal":{"objective":"G","status":"paused"}}}"#)
        try await wait { if case .paused(let reason?, false)? = model.goals[id]?.state { reason.contains("its limit") } else { false } }
        await model.services.pool.shutdownAll()
    }

    /// Codex makes each call a message: those running at once are one live row, as they'll be in the file.
    @Test func callsRunningAtOnceAreOneLiveRow() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        func started(_ json: String) { codex.connection(id)?.emit(#"{"method":"item/started","params":{"threadId":"thread-\#(id.rawValue)","item":\#(json)}}"#) }
        // An old failure goes once something starts.
        model.processStatus = "Couldn't start Codex: 4 Sessions are busy."
        await model.sendTyped("Start them")
        #expect(model.processStatus == nil)
        started(#"{"type":"commandExecution","id":"a","processId":"1","command":"sleep 1","commandActions":[]}"#)
        started(#"{"type":"commandExecution","id":"b","processId":"2","command":"sleep 2","commandActions":[]}"#)
        started(#"{"type":"dynamicToolCall","id":"w","namespace":"\#(AppToolNames.server("turn"))","tool":"wrap_up","arguments":{}}"#)
        let rt = try #require(model.runtimes[id])
        try await wait { rt.inFlight.count == 3 && rt.inFlight.allSatisfy { !$0.isEmpty } }
        let live = rt.liveRows(openRun: false).compactMap { if case .message(let m) = $0 { m } else { nil } }
        #expect(live.map(\.id) == ["a"])
        let parts = InFlightRowView.parts(try #require(live.first).shown)
        guard parts.count == 1, case .run(let run) = parts[0], case .toolRun(let summary, _, _) = InFlightRowView.run(run) else { Issue.record("not one run"); return }
        #expect(summary == "Ran 2 commands …")
        codex.endTurn(id)
        try await wait { rt.isTurnActive == false }
        await model.services.pool.shutdownAll()
    }

    @Test func aSkillIsSentInCodexsSpelling() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        try skill("greet", in: root.appending(path: ".agents/skills/greet"))
        model.harnesses.readCommands(repos: [root]) { .default($0) }
        try await wait { model.commands(of: id)?.entry(named: "greet") != nil }
        await model.run(try #require(model.commands(of: id)?.entry(named: "greet")), args: "Ada")
        let input = codex.sent(id, "turn/start").first?["input"]?.arrayValue ?? []
        #expect(input.first?["text"] == "$greet Ada" && input.last?["path"]?.stringValue?.hasSuffix("greet/SKILL.md") == true)
        // While its turn runs, what would stop it goes back to the composer.
        await model.sendTyped("/review the parser")
        #expect(model.composer.prefill == "/review the parser" && codex.sent(id, "review/start").isEmpty)
        #expect(model.processStatus == "Couldn't run /review the parser: wait for the turn to finish, or stop it.")
        // Not a command: text, as Codex has no terminal to run it in here.
        codex.endTurn(id)
        try await wait { model.runtimes[id]?.isTurnActive == false }
        await model.sendTyped("/unknown thing")
        #expect(codex.prompts(id).last == "/unknown thing")
        await model.services.pool.shutdownAll()
    }

    /// It has no line, so no prompt is shown waiting for one; the turn before it is closed meanwhile, and open again for what comes next.
    @Test func compactingShowsNoPrompt() async throws {
        let (model, codex, id, root) = try await forkable()
        defer { try? FileManager.default.removeItem(at: root) }
        await model.sendTyped("/compact")
        #expect(codex.sent(id, "thread/compact/start").count == 1 && codex.prompts(id).isEmpty)
        let runtime = try #require(model.runtimes[id])
        #expect(runtime.pendingPrompts.isEmpty && model.prompts.starting[id] == nil && runtime.failure == nil)
        try await wait { runtime.isTurnActive }
        #expect(model.transcript?.promptSent == true)
        codex.connection(id)?.emit(#"{"method":"turn/completed","params":{"threadId":"thread-\#(id.rawValue)","turn":{"id":"K","status":"completed"}}}"#)
        try await wait { !runtime.isTurnActive }
        await model.services.pool.shutdownAll()
    }

    @Test func aNewSessionHasNothingToCompact() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        model.setDraftHarness(.codex, for: model.startNewSession(folder: root))
        await model.sendTyped("/compact")
        #expect(model.processStatus == "Couldn't run /compact: there’s nothing to compact yet." && codex.sessions.isEmpty)
    }
}

enum CodexIndexSample {
    static let thread = "01a2b230-4836-7410-99df-429e538d9977"
    static let text = """
        {"timestamp":"2026-12-26T10:00:00.000Z","type":"session_meta","payload":{"id":"\(thread)","cwd":"/Users/test/repo","source":"vscode"}}
        {"timestamp":"2026-12-26T10:00:01.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"p","content":[{"type":"text","text":"Hi"}]}}}

        """
}
