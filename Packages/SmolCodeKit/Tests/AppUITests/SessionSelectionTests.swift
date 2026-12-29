import AppCore
import Foundation
import Observation
import ReadModel
import TestFixtures
import Testing
@testable import AppUI
import Runners

/// What selecting a Session does, and in which order, and how the shown transcript is replaced. Nothing real is launched.
@MainActor
struct SessionSelectionTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "selection-\(UUID().uuidString)").resolvingSymlinksInPath()
    let model: AppModel
    let launcher = ManyLauncher(), terminals = FakeTerminals()

    init() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "projects/-client-app"), withIntermediateDirectories: true)
        model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                             inMemoryIndex: true, defaults: MemoryDefaults())
        model.harnesses.claude.launcher = launcher
        model.harnesses.claude.terminalLauncher = terminals
    }

    private func end() async {
        await model.services.pool.shutdownAll()
        try? FileManager.default.removeItem(at: root)
    }

    private func eventually(_ holds: () -> Bool) async throws {
        for _ in 0..<1000 where !holds() { try await Task.sleep(for: .milliseconds(2)) }
        try #require(holds())
    }

    /// A Session's file: each prompt and its reply. Prompts are named by their text.
    private func write(_ id: String, _ prompts: [String], from parent: String? = nil) throws -> URL {
        var last: String?
        let lines = prompts.flatMap { text -> [String] in
            func line(_ type: String, _ uuid: String, _ message: String) -> String {
                defer { last = uuid }
                let before = last.map { #""\#($0)""# } ?? "null"
                return #"{"type":"\#(type)","uuid":"\#(uuid)","parentUuid":\#(before),"sessionId":"\#(id)","cwd":"\#(root.path)","timestamp":"2026-12-26T10:00:00.000Z","message":\#(message)}"#
            }
            return [line("user", "p-\(text)", #"{"role":"user","content":"\#(text)"}"#),
                    line("assistant", "a-\(text)", #"{"id":"m-\#(text)","role":"assistant","model":"claude-opus-5-6","content":[{"type":"text","text":"Re \#(text)"}]}"#)]
        }
        let file = root.appending(path: "projects/-client-app/\(id).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private var prompts: [String] { model.transcript.map { t in t.rows.compactMap(t.promptText(of:)) } ?? [] }

    /// Two indexed Sessions, the first one shown.
    private func two() async throws -> (SessionID, SessionID) {
        _ = try write("a", ["One", "Two", "Three"])
        _ = try write("b", ["Other"])
        await model.indexInBackground()
        model.select(SessionID("a"))
        try await eventually { prompts.count == 3 && model.selectedSession?.id == "a" }
        return (SessionID("a"), SessionID("b"))
    }

    // MARK: Selecting

    @Test(.timeLimit(.minutes(1))) func anIndexedSessionIsShownAndFollowed() async throws {
        let (a, b) = try await two()
        let first = try #require(model.transcript)
        #expect(first.isWatching)
        model.select(a)
        #expect(model.transcript === first)  // the same one: nothing happens
        model.select(b)
        // At once, the record too: nothing shows the last one's any more.
        #expect(model.selectedSessionID == b && model.transcript?.sessionID == b && model.transcript?.isWatching == true && !first.isWatching)
        #expect(model.selectedSession?.id == "b")
        try await eventually { prompts == ["Other"] }
        // Back to the first: as it was left, without reading it again.
        model.select(a)
        #expect(model.transcript === first && first.isWatching && prompts.count == 3)
        model.select(b)
        // What its file gets is shown, whoever noticed it.
        let file = try write("b", ["Other", "More"])
        try await model.indexer.filesChanged([file], open: b)
        try await eventually { prompts == ["Other", "More"] }
        model.select(nil)
        #expect(model.selectedSessionID == nil && model.selectedSession == nil && model.transcript == nil)
        await end()
    }

    @Test(.timeLimit(.minutes(1))) func anUnknownSessionShowsNothing() async throws {
        let (_, _) = try await two()
        model.select(SessionID("gone"))
        #expect(model.selectedSessionID == nil && model.selectedSession == nil && model.transcript == nil)
        await end()
    }

    /// What others read when one part changes is what's there by then: the ID first, the composer's text last.
    @Test(.timeLimit(.minutes(1))) func everythingChangesInOrder() async throws {
        let (a, b) = try await two()
        await model.terminals.open(b)
        await model.changes.read(nil) { true }
        model.composer.giveBack("Unsent", to: b, shown: a)
        @MainActor final class Log { var names: [String] = [] }
        let log = Log(), model = model
        func track(_ name: String, _ read: () -> Void) {
            withObservationTracking(read) { MainActor.assumeIsolated { log.names.append(name) } }
        }
        track("id") { _ = model.selectedSessionID }
        track("surface") { _ = model.toggles.selected("mainSurface") }
        track("transcript") { _ = model.transcript }
        track("changes") { _ = model.changes.files }
        track("composer") { _ = model.composer.prefill }
        #expect(model.changes.files != nil)
        model.select(b)
        #expect(log.names == ["id", "surface", "transcript", "changes", "composer"])
        #expect(model.changes.files == nil && model.composer.prefill == "Unsent" && model.terminals.isShown)
        await end()
    }

    /// The surface is the Session's: the terminal while it runs there, or as the setting says, but never for a fork from a message.
    @Test(.timeLimit(.minutes(1))) func theSurfaceFollowsTheSession() async throws {
        let (a, b) = try await two()
        #expect(!model.terminals.isShown)
        model.defaults.set(true, forKey: "terminalByDefault")
        model.select(b)
        #expect(model.terminals.isShown)
        await model.forks.fork(a, at: "a-One")
        #expect(model.pendingForks[try #require(model.selectedSessionID)] != nil && !model.terminals.isShown)
        await end()
    }

    // MARK: What waited for it

    /// A rewind that waits for its prompt hides the same rows again, and an unsent prompt goes in front of the message rewound to.
    @Test(.timeLimit(.minutes(1))) func aPendingRewindAndAnUnsentPromptComeBack() async throws {
        let (a, b) = try await two()
        let row = try #require(model.transcript?.rows.first { model.transcript?.promptText(of: $0) == "Two" })
        _ = try await model.processes.start(a)
        let rewind = Task { await model.rewinds.confirm(RewindRequest(session: a, row: row, promptUUID: "p-Two", anchor: "a-One", text: "Two", canRestoreCode: false), restoreCode: false) }
        await Task.yield()
        model.select(b)
        #expect(await rewind.value && model.composer.prefill == nil)
        model.composer.giveBack("Unsent", to: a, shown: b)
        model.select(a)
        #expect(model.transcript?.hiddenRange != nil && model.composer.prefill == "Unsent\n\nTwo")
        try await eventually { prompts == ["One"] }
        // Undone, everything is back.
        model.rewinds.undo(a)
        #expect(prompts == ["One", "Two", "Three"])
        await end()
    }

    // MARK: Another file for the shown transcript

    /// A fork shows its parent's conversation until its own file is read (ADR 0176).
    @Test(.timeLimit(.minutes(1))) func aForksPreviewIsReplacedByItsOwnFile() async throws {
        let (a, _) = try await two()
        await model.forks.fork(a, at: "a-Two")
        let fork = try #require(model.selectedSessionID), preview = try #require(model.transcript)
        #expect(fork != a && preview.preview?.parent == a && preview.fileURL.lastPathComponent == "a.jsonl" && !preview.isWatching)
        try await eventually { prompts == ["One", "Two"] }
        let file = try write(fork.rawValue, ["One", "Two", "Mine"])
        try await model.indexer.filesChanged([file], open: fork)
        try await eventually { model.transcript !== preview }
        let own = try #require(model.transcript)
        #expect(own.fileURL.lastPathComponent == file.lastPathComponent && own.preview == nil && own.isWatching && prompts == ["One", "Two", "Mine"])
        #expect(own.forkOrigin?.parent == a && own.forkOrigin?.copiedPrompts.isSuperset(of: ["p-One", "p-Two"]) == true && own.forkParentTitle == preview.forkParentTitle)
        await end()
    }

    /// Its own file is read, but the user has left: nothing is put in front of them.
    @Test(.timeLimit(.minutes(1))) func aReplacementThatComesTooLateIsDropped() async throws {
        let (a, b) = try await two()
        await model.forks.fork(a, at: "a-Two")
        let fork = try #require(model.selectedSessionID)
        let file = try write(fork.rawValue, ["One", "Two", "Mine"])
        try await model.indexer.filesChanged([file], open: fork)
        model.select(b)
        try await eventually { prompts == ["Other"] }
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.transcript?.sessionID == b && prompts == ["Other"])
        // Back, it's an ordinary indexed Session.
        model.select(fork)
        try await eventually { prompts == ["One", "Two", "Mine"] }
        await end()
    }

    /// The same file asked for twice is read once, and what the user opened stays open.
    @Test(.timeLimit(.minutes(1))) func aMovedTranscriptIsReadBeforeItsShown() async throws {
        let (a, _) = try await two()
        let old = try #require(model.transcript), row = try #require(old.rows.first).firstOffset
        old.expanded.insert(row)
        let new = root.appending(path: "projects/-client-app/moved.jsonl")
        try FileManager.default.copyItem(at: old.fileURL, to: new)
        async let first: Void = model.selection.showMoved(to: new, of: a)
        async let second: Void = model.selection.showMoved(to: new, of: a)
        #expect(model.transcript === old)
        _ = await (first, second)
        let shown = try #require(model.transcript)
        #expect(shown !== old && shown.fileURL == new && shown.isWatching && !old.isWatching && prompts.count == 3 && shown.expanded.contains(row))
        await model.selection.showMoved(to: new, of: a)
        await model.selection.showMoved(to: old.fileURL, of: SessionID("b"))  // not the shown one's
        #expect(model.transcript === shown)
        await end()
    }

    /// Asked for another file while one is read: the last one asked for is shown, though the first is read sooner.
    @Test(.timeLimit(.minutes(1))) func theLastMoveWins() async throws {
        let (a, _) = try await two()
        let short = try write("short", ["Short"]), long = try write("long", (0..<2000).map { "Long \($0)" })
        let first = Task { await model.selection.showMoved(to: short, of: a) }
        let last = Task { await model.selection.showMoved(to: long, of: a) }
        _ = await (first.value, last.value)
        #expect(model.transcript?.fileURL == long && prompts.count == 2000)
        await end()
    }

    /// What was being read when the Session was left doesn't stand in for the same file asked for once it's back.
    @Test(.timeLimit(.minutes(1))) func aMoveIsReadAgainAfterLeaving() async throws {
        let (a, b) = try await two()
        let new = try write("moved", (0..<2000).map { "Moved \($0)" })
        let left = Task { await model.selection.showMoved(to: new, of: a) }
        await Task.yield()
        model.select(b)
        model.select(a)
        let back = Task { await model.selection.showMoved(to: new, of: a) }
        _ = await (left.value, back.value)
        #expect(model.transcript?.fileURL == new && prompts.count == 2000)
        await end()
    }

    /// A draft has no file yet: where it'll be follows its folder, also when it's started.
    @Test(.timeLimit(.minutes(1))) func aDraftsTranscriptFollowsItsFolder() async throws {
        let id = model.startNewSession(folder: nil)
        #expect(model.transcript?.fileURL.path.contains("/Drafts/") == true)
        model.setDraftFolder(root, for: id)
        let there = try #require(model.transcript?.fileURL)
        #expect(there == model.transcriptURL(cwd: root, id: id) && model.transcript?.isWatching == false)
        model.setDraftFolder(nil, for: id)
        model.commitDraft(id)
        let scratch = try #require(model.drafts.newSessions[id])
        #expect(model.transcript?.fileURL == model.transcriptURL(cwd: scratch, id: id))
        // Not the shown one's: nothing changes.
        let other = model.startNewSession(folder: root), shown = model.transcript
        model.setDraftFolder(root, for: id)
        #expect(model.selectedSessionID == other && model.transcript === shown)
        await end()
    }
}
