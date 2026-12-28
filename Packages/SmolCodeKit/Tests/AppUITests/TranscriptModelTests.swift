import AppCore
import Foundation
import ReadModel
import SessionIndex
import TestFixtures
import SwiftUI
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

    /// Opt in with OUTLINE_BENCHMARK=<transcript path>. Times the first read and two reopens through publication.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OUTLINE_BENCHMARK"] != nil))
    func benchmarkRecentOutline() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["OUTLINE_BENCHMARK"])
        let file = URL(fileURLWithPath: path)
        let cache = RecentOutlines()
        for _ in 0..<3 {
            let model = TranscriptModel(sessionID: SessionID("large"), fileURL: file)
            model.outlines = cache
            let start = ContinuousClock.now
            await model.refresh()
            let opened = ContinuousClock.now
            model.saveOutline()
            print("Outline benchmark", model.rows.count, opened - start, "save", ContinuousClock.now - opened, cache.bytes)
            try #require(cache.bytes > 0, "The transcript could not be cached within the outline budget")
        }
    }

    @Test func reopenedOutlineKeepsTailStateButStartsWithFreshViewState() async throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let full = try Data(contentsOf: source)
        let cut = full.count / 2
        let file = try tempCopy(of: source, bytes: cut)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let cache = RecentOutlines()
        let first = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
        first.outlines = cache
        await first.refresh()
        first.hiddenBefore = ByteOffset(cut)
        first.saveOutline()
        #expect(cache.bytes > 0)

        let next = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
        next.outlines = cache
        await next.refresh()
        #expect(cache.bytes == 0)
        #expect(!next.rows.isEmpty)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: full[cut...])
        try handle.close()
        await next.refresh()
        var expected = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: source).extendOutline(&expected)
        #expect(next.rows == expected.rows)
        #expect(next.recentMessageLines == expected.recentMessageLines)
    }

    /// The first open shares the index's read, but not behind the read of another, long Session.
    @Test(.timeLimit(.minutes(1))) func aFirstOpenDoesntWaitForAnotherSessionsRead() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "busy-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "-tmp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ id: String, lines: Int) throws -> URL {
            let url = folder.appending(path: "\(id).jsonl")
            let text = (0..<lines).map {
                #"{"type":"user","uuid":"\#(id)\#($0)","sessionId":"\#(id)","cwd":"/tmp","message":{"role":"user","content":"Prompt"}}"# + "\n"
            }.joined()
            try Data(text.utf8).write(to: url)
            return url
        }
        _ = try write("long", lines: 40_000)
        let short = try write("short", lines: 2)
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(root)])
        try await indexer.scan()
        var longIsRead = false
        let long = Task { _ = try await indexer.consume(SessionID("long")); longIsRead = true }
        while !indexer.isBusy { await Task.yield() }
        let model = TranscriptModel(sessionID: SessionID("short"), fileURL: short)
        model.initialIndexer = indexer
        await model.refresh()
        #expect(model.rows.count == 2 && !longIsRead)
        try await long.value
        while try indexer.store.session(SessionID("short"))?.dirty != false { try await Task.sleep(for: .milliseconds(5)) }  // indexed too
    }

    /// A Session that worked on while another one was open: only what it wrote since is read.
    @Test func anOutlineIsReusedAfterItsFileGrew() async throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let full = try Data(contentsOf: source)
        let file = try tempCopy(of: source, bytes: full.count / 2)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let cache = RecentOutlines()
        let first = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
        first.outlines = cache
        await first.refresh()
        first.saveOutline()
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: full[(full.count / 2)...])
        try handle.close()

        let grown = try #require(TranscriptFileReader(fileURL: file).revision)
        #expect(!cache.isCurrent(file, revision: grown))
        let kept = try #require(cache.take(file, revision: grown, matching: .init()))
        #expect(kept.readOffset == first.readOffset)
        first.saveOutline()
        let next = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
        next.outlines = cache
        await next.refresh()
        var expected = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: source).extendOutline(&expected)
        #expect(cache.bytes == 0 && next.rows == expected.rows && next.readOffset == expected.readOffset)
        #expect(next.recentMessageLines == expected.recentMessageLines)
    }

    /// Rewritten in place, to something longer: same file and more bytes, but not the same conversation.
    @Test(arguments: [true, false]) func aLongerRewriteIsReadFromTheStart(closed: Bool) async throws {
        let m = Fixtures.manifest
        let old = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let file = try tempCopy(of: old, bytes: .max)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let cache = RecentOutlines()
        var model = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
        model.outlines = cache
        await model.refresh()
        let before = model.rows
        if closed { model.saveOutline() }

        // Another first line shifts everything after it.
        let line = #"{"type":"user","uuid":"11111111-0000-4000-8000-000000000000","parentUuid":null,"sessionId":"x","timestamp":"2026-12-28T10:00:00.000Z","message":{"role":"user","content":"new"}}"# + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(line.utf8) + Data(contentsOf: old))
        try handle.close()

        if closed {
            model = TranscriptModel(sessionID: SessionID("x"), fileURL: file, splitErrors: false)
            model.outlines = cache
        }
        await model.refresh()
        var expected = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: file).extendOutline(&expected)
        #expect(model.rows == expected.rows && model.rows != before)
    }

    @Test func outlineBudgetAndInvalidation() throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let file = try tempCopy(of: source, bytes: 4096)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let reader = TranscriptFileReader(fileURL: file)
        let version = try #require(reader.revision)
        var outline = TranscriptOutlineBuilder()
        try reader.extendOutline(&outline)
        let cache = RecentOutlines(budget: outline.estimatedBytes)
        let other = file.appendingPathExtension("other")
        cache.insert(outline, for: other, revision: version)
        cache.insert(outline, for: file, revision: version)
        #expect(cache.take(other, revision: version, matching: outline) == nil)
        #expect(cache.take(file, revision: version, matching: .init(splitErrors: true)) == nil)
        cache.insert(outline, for: file, revision: version)
        #expect(cache.take(file, revision: version, matching: .init(includeUnsupported: true)) == nil)
        cache.insert(outline, for: file, revision: version)
        try Data(repeating: 32, count: 4096).write(to: file, options: .atomic)
        let replacement = try #require(reader.revision)
        #expect(cache.take(file, revision: replacement, matching: outline) == nil)
        let tiny = RecentOutlines(budget: outline.estimatedBytes - 1)
        tiny.insert(outline, for: file, revision: version)
        #expect(tiny.bytes == 0)
    }

    @Test func recentOutlinesDropTheLeastRecentlyClosed() throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoA"]!, session: m.sessions["basic"]!)
        let revision = try #require(TranscriptFileReader(fileURL: source).revision)
        let cache = RecentOutlines()
        let builder = TranscriptOutlineBuilder()
        let urls = (0...8).map { source.appendingPathExtension(String($0)) }
        for url in urls.dropLast() { cache.insert(builder, for: url, revision: revision) }
        let first = try #require(cache.take(urls[0], revision: revision, matching: builder))
        cache.insert(first, for: urls[0], revision: revision)
        cache.insert(builder, for: urls[8], revision: revision)
        #expect(cache.take(urls[1], revision: revision, matching: builder) == nil)
        #expect(cache.take(urls[0], revision: revision, matching: builder) != nil)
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

    /// ADR 0176: a fork before its first prompt shows its parent up to the line it keeps; a started fork's
    /// "Forked from" line goes under the row before its first own prompt.
    @Test func aForkShowsWhatItCopiedAndWhereItBranched() async throws {
        let m = Fixtures.manifest
        let source = Fixtures.transcript(cwd: m.cwds["repoB"]!, session: m.sessions["mixed"]!)
        let parent = SessionID("parent")
        var outline = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: source).extendOutline(&outline)
        let all = outline.rows
        let prompts = all.indices.filter { all[$0].isPromptLike }
        try #require(prompts.count >= 2)

        // Whole: every row, the line under the last.
        let whole = TranscriptModel(sessionID: SessionID("fork"), fileURL: source, preview: .init(parent: parent, through: nil))
        await whole.refresh()
        #expect(whole.rows == all && whole.forkPoint == all.last?.id && whole.forkParent == parent)

        // From the reply before the second prompt: the rows up to it.
        let cutRow = all[prompts[1] - 1]
        let through = try #require(whole.lastUUID(of: cutRow))
        let fromHere = TranscriptModel(sessionID: SessionID("fork"), fileURL: source, preview: .init(parent: parent, through: through))
        await fromHere.refresh()
        #expect(fromHere.rows == Array(all[..<prompts[1]]) && fromHere.forkPoint == cutRow.id)

        // Started: the rows up to the second prompt were copied; the second prompt is the fork's own.
        guard case .prompt(let firstUUID?, _) = all[prompts[0]] else { Issue.record("no prompt uuid"); return }
        let started = TranscriptModel(sessionID: SessionID("fork"), fileURL: source)
        started.forkOrigin = ForkOrigin(parent: parent, copiedPrompts: [firstUUID])
        await started.refresh()
        #expect(started.forkPoint == cutRow.id)
        started.forkOrigin = nil
        #expect(started.forkPoint == nil)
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
        let later = Date().addingTimeInterval(ActivityMonitor.recentWrite + 1)
        #expect(!monitor.isWorking(id, now: later))
        // When the write stops counting, the Session is done, not reviewed.
        monitor.noteTransitions(now: later)
        #expect(monitor.finished.contains(id))
    }

    /// A write stops counting after `recentWrite`: the next event (here another Session's write) takes it out.
    @Test func writesExpire() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "reg-\(UUID().uuidString)")
        let monitor = ActivityMonitor(registry: .init(directory: dir))
        let t0 = Date()
        monitor.transcriptsChanged([URL(fileURLWithPath: "/p/f/a.jsonl")], now: t0)
        monitor.transcriptsChanged([URL(fileURLWithPath: "/p/f/b.jsonl")], now: t0.addingTimeInterval(ActivityMonitor.recentWrite + 1))
        #expect(monitor.writing == [SessionID("b")])
        #expect(monitor.finished == [SessionID("a")])
        // A subagent's transcript isn't a Session.
        monitor.transcriptsChanged([URL(fileURLWithPath: "/p/f/b/subagents/agent-1.jsonl")], now: t0)
        #expect(monitor.writing == [SessionID("b")])
    }

    /// The idle timeout stops the app's own process; the CLI appends a few lines while exiting. That isn't
    /// work elsewhere: no "working" pulse, and no "done, not reviewed" after it.
    @Test func ownProcessWritesAreNotActivity() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "reg-\(UUID().uuidString)")
        let monitor = ActivityMonitor(registry: .init(directory: dir))
        let id = SessionID("abc")
        let file = URL(fileURLWithPath: "/p/f/abc.jsonl")
        var own: Set<SessionID> = [id]
        monitor.ownProcesses = { own }
        let t0 = Date()
        monitor.transcriptsChanged([file], now: t0)
        #expect(!monitor.isWorking(id, now: t0))
        // The process exits; its last lines land a moment later. AppModel still names it own for `ownExitGrace`
        // after its Runner's exit.
        monitor.transcriptsChanged([file], now: t0.addingTimeInterval(1))
        #expect(!monitor.isWorking(id, now: t0.addingTimeInterval(1)))
        monitor.noteTransitions(now: t0.addingTimeInterval(2))
        monitor.noteTransitions(now: t0.addingTimeInterval(30))
        #expect(!monitor.finished.contains(id))
        // Long after, a write is someone else's again (a terminal resumed the Session).
        own = []
        let later = t0.addingTimeInterval(ActivityMonitor.ownExitGrace + 1)
        monitor.transcriptsChanged([file], now: later)
        #expect(monitor.isWorking(id, now: later))
    }
}

extension ActivityMonitorTests {
    /// A driver that can tell says who works (ADR 0231): until it says otherwise, however quiet the file is.
    @Test func reportedSessionsWorkUntilTheReportChanges() {
        let monitor = ActivityMonitor(registry: .init(directory: FileManager.default.temporaryDirectory.appending(path: "reg-\(UUID().uuidString)")))
        let id = SessionID("abc"), later = Date().addingTimeInterval(3600)
        monitor.setReported([id], of: .codex)
        #expect(monitor.isWorking(id, now: later))
        monitor.noteTransitions(now: later)
        #expect(monitor.finished.isEmpty)
        monitor.setReported([], of: .codex)
        #expect(!monitor.isWorking(id))
        #expect(monitor.finished == [id])
    }

    /// The process speaks for a Session this app runs.
    @Test func anOwnProcessOverrulesTheReport() {
        let monitor = ActivityMonitor(registry: .init(directory: FileManager.default.temporaryDirectory.appending(path: "reg-\(UUID().uuidString)")))
        let id = SessionID("abc")
        monitor.ownProcesses = { [id] }
        monitor.setReported([id], of: .codex)
        #expect(!monitor.isWorking(id))
        monitor.setReported([], of: .codex)
        #expect(monitor.finished.isEmpty)
    }
}

/// Action bars and pending rewinds (ADR 0059).
@MainActor
struct TranscriptTurnTests {
    private func line(_ type: String, _ uuid: String, parent: String?, _ body: String) -> String {
        let p = parent.map { "\"\($0)\"" } ?? "null"
        let message = type == "user"
            ? "{\"role\":\"user\",\"content\":\"\(body)\"}"
            : "{\"id\":\"msg_\(uuid)\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"\(body)\"}]}"
        return "{\"parentUuid\":\(p),\"isSidechain\":false,\"type\":\"\(type)\",\"uuid\":\"\(uuid)\",\"timestamp\":\"2026-11-28T09:00:00.000Z\",\"sessionId\":\"s\",\"message\":\(message)}\n"
    }

    private func model(_ lines: [String]) async throws -> (TranscriptModel, URL) {
        let u = FileManager.default.temporaryDirectory.appending(path: "turns-\(UUID().uuidString).jsonl")
        try lines.joined().write(to: u, atomically: true, encoding: .utf8)
        let m = TranscriptModel(sessionID: SessionID("t"), fileURL: u)
        await m.refresh()
        return (m, u)
    }

    @Test func replyGroupsCopyAndAnchors() async throws {
        let (m, _) = try await model([
            line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
            line("assistant", "a1b", parent: "a1", "more"),
            line("user", "u2", parent: "a1b", "two"), line("assistant", "a2", parent: "u2", "TWO"),
        ])
        // Rows: prompt, reply (one message.id each → two rows), prompt, reply.
        #expect(m.rows.count == 5)
        #expect(m.groupEnd(of: 0) == nil)
        #expect(m.groupEnd(of: 1) == 2 && m.groupEnd(of: 2) == 2)
        #expect(m.groupEnd(of: 4) == 4)
        #expect(m.replyText(endingAt: 2) == "ONE\n\nmore")
        // Forking or rewinding before the second prompt keeps up to the last line before it.
        #expect(m.anchor(before: 3) == "a1b")
        #expect(m.anchor(before: 0) == nil)
        #expect(m.timestamp(of: m.rows[4]) != nil)
    }

    @Test func aPendingRewindHidesTheRestUntilTheBranchLands() async throws {
        let (m, u) = try await model([
            line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
            line("user", "u2", parent: "a1", "two"), line("assistant", "a2", parent: "u2", "TWO"),
        ])
        let range = m.rangeHidden(from: m.rows[2])
        m.hide(range)
        #expect(m.rows.count == 2)
        // The CLI writes the new branch: the new prompt shows, the old rows stay hidden (now by the outline).
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd()
        try h.write(contentsOf: Data((line("user", "u3", parent: "a1", "three") + line("assistant", "a3", parent: "u3", "THREE")).utf8))
        try h.close()
        await m.refresh()
        #expect(m.rows.count == 4)
        #expect(m.promptText(of: m.rows[2]) == "three")
        m.unhide()
        #expect(m.rows.count == 4)
    }

    @Test func undoShowsTheConversationAgain() async throws {
        let (m, _) = try await model([
            line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
            line("user", "u2", parent: "a1", "two"),
        ])
        m.hide(m.rangeHidden(from: m.rows[2]))
        #expect(m.rows.count == 2)
        m.unhide()
        #expect(m.rows.count == 3)
    }
}

/// A turn the user stopped (cli-facts, "Interrupt"): the CLI's rejection text and its `[Request interrupted…]`
/// line show as a quiet "Stopped", not as a red error and a message the user typed.
@MainActor
struct StoppedTurnTests {
    private let rejection = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed. Correction to the text above: this call was stopped while running, not refused before it ran."

    private func transcript() -> String {
        let head = #""isSidechain":false,"timestamp":"2026-11-30T11:54:40.000Z","sessionId":"s""#
        return [
            #"{"parentUuid":null,"type":"user","uuid":"u1",\#(head),"message":{"role":"user","content":"What's up?"}}"#,
            #"{"parentUuid":"u1","type":"assistant","uuid":"a1",\#(head),"message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git status"}}]}}"#,
            #"{"parentUuid":"a1","type":"user","uuid":"r1",\#(head),"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"\#(rejection)"}]}}"#,
            #"{"parentUuid":"r1","type":"user","uuid":"i1","rowSource":"harness",\#(head),"message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#,
        ].joined(separator: "\n") + "\n"
    }

    @Test func aStoppedToolAndTheInterruptLineReadAsStopped() async throws {
        let u = FileManager.default.temporaryDirectory.appending(path: "stopped-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: u) }
        try transcript().write(to: u, atomically: true, encoding: .utf8)
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        // Prompt, the run, the stop: the interrupt line is no prompt.
        #expect(m.rows.count == 3)
        #expect(m.rows.filter(\.isPromptLike).count == 1)
        guard case .stopped = m.rows[2] else { Issue.record("last row should be the stop: \(m.rows[2])"); return }
        guard case .toolRun(_, let steps, _) = m.content(for: m.rows[1]) else { Issue.record("expected a tool run"); return }
        #expect(steps[0].stop == .stopped)
        #expect(!steps[0].isError)
        #expect(steps[0].result == nil)  // the CLI's text to the model stays out of sight
    }

    @Test func rejectionTextIsRecognised() {
        #expect(Interruption.toolStop(rejection) == .stopped)
        #expect(Interruption.toolStop("The user doesn't want to proceed with this tool use. The tool use was rejected.") == .declined(note: nil))
        #expect(Interruption.toolStop("The user doesn't want to proceed with this tool use. … the user said:\nOn selected text:\n> x\nfix it")
                == .declined(note: "On selected text:\n> x\nfix it"))
        #expect(Interruption.toolStop("Exit code 1") == nil)
        #expect(Interruption.isMarker("[Request interrupted by user]"))
        #expect(Interruption.isMarker("[Request interrupted by user for tool use]"))
        #expect(!Interruption.isMarker("[Request interrupted by user] please continue with the other thing instead, thanks a lot"))
    }
}

/// Task list rows (ADR 0104, 0105): only the running turn's newest list shows, folded up to its own last call.
@MainActor
struct TaskListRowTests {
    private func plan(_ uuid: String, _ id: String, _ input: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"mcp__ccd_turn__update_plan","input":\#(input)}]}}"#
    }
    private func result(_ uuid: String, _ id: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#
    }
    private func text(_ uuid: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"text","text":"working"}]}}"#
    }
    private func prompt(_ uuid: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":"go"},"promptSource":"typed","origin":{"kind":"human"}}"#
    }
    private func append(_ lines: [String], to u: URL) throws {
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd()
        try h.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try h.close()
    }
    private func taskLists(_ m: TranscriptModel) -> [TranscriptRow] { m.rows.filter { if case .taskList = $0 { true } else { false } } }

    @Test func onlyTheRunningTurnsNewestListShows() async throws {
        let u = FileManager.default.temporaryDirectory.appending(path: "tasklist-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: u) }
        let first = [
            prompt("u1"),
            plan("a1", "p1", #"{"items":[{"content":"one","status":"in_progress"},{"content":"two","status":"pending"},{"content":"three","status":"pending"}]}"#),
            result("r1", "p1"), text("a2"),
        ]
        try (first.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        #expect(taskLists(m).isEmpty)  // no turn running: no list
        m.turnLive = true
        guard let row = taskLists(m).first, case .taskList(let l1) = m.content(for: row) else { Issue.record("rows: \(m.rows)"); return }
        #expect(l1.completed == 0 && l1.current?.text == "one")

        // Two advances in later stretches: still one list, at the newest update.
        try append([plan("a3", "p2", #"{"advance":true}"#), result("r3", "p2"), text("a4"),
                    plan("a5", "p3", #"{"advance":true}"#), result("r5", "p3")], to: u)
        await m.refresh()
        #expect(taskLists(m).count == 1)
        guard let newest = taskLists(m).first, m.rows.last?.id == newest.id,
              case .taskList(let l3) = m.content(for: newest) else { Issue.record("rows: \(m.rows)"); return }
        #expect(l3.completed == 2 && l3.current?.text == "three")

        // A new prompt: the earlier turn's list isn't this turn's.
        try append([prompt("u2")], to: u)
        await m.refresh()
        #expect(taskLists(m).isEmpty)

        m.turnLive = false
        #expect(taskLists(m).isEmpty)
    }

    @Test func theLastGroupsPendingCallIsRunningOnlyWhileTheTurnRuns() async throws {
        let u = FileManager.default.temporaryDirectory.appending(path: "running-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: u) }
        let lines = [
            prompt("u1"),
            #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-03T10:00:00.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"git pull","description":"Pull from origin"}}]}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        let run = m.rows[1]
        #expect(m.runningStep(of: run) == nil)
        m.turnLive = true
        #expect(m.runningStep(of: run) == 0)
        guard case .toolRun(_, let steps, _) = m.content(for: run) else { Issue.record("no run"); return }
        #expect(steps[0].activity == "Pull from origin" && steps[0].startedAt != nil)

        try append([result("r1", "b1")], to: u)
        await m.refresh()
        #expect(m.runningStep(of: m.rows[1]) == nil)
    }

    @Test func elapsedReadsLikeTheDesktopApp() {
        #expect(Disclosure<EmptyView>.elapsed(11.4) == "11s")
        #expect(Disclosure<EmptyView>.elapsed(104) == "1m 44s")
    }
}

/// Desktop-like group titles and answered questions (ADR 0107).
@MainActor
struct StepTitleAndQuestionTests {
    private func write(_ lines: [String]) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "q-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        return u
    }
    private let prompt = #"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"},"promptSource":"typed","origin":{"kind":"human"}}"#
    private func bash(_ uuid: String, _ id: String, _ description: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"git pull","description":"\#(description)"}}]}}"#
    }
    private func result(_ uuid: String, _ id: String, error: Bool = false, extra: String = "") -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"done","is_error":\#(error)}]}\#(extra)}"#
    }

    @Test func oneCommandReadsAsItsFinishedDescription() async throws {
        let u = try write([prompt, bash("a1", "b1", "Pull master, temporarily stashing local edits"), result("r1", "b1"),
                           #"{"type":"assistant","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"ok"}]}}"#,
                           bash("a3", "b2", "Switch to master and pull latest from origin"), result("r3", "b2", error: true),
                           #"{"type":"assistant","uuid":"a4","message":{"id":"m4","role":"assistant","content":[{"type":"text","text":"ok"}]}}"#,
                           bash("a5", "b3", "Run tests"), result("r5", "b3"), bash("a6", "b4", "Lint"), result("r6", "b4")])
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        let titles = m.rows.compactMap { r -> String? in if case .toolRun(let t, _, _) = m.content(for: r) { t } else { nil } }
        #expect(titles == ["Pulled master, temporarily stashing local edits",
                           "Switch to master and pull latest from origin",  // failed: as written
                           "Ran 2 commands"])
    }

    @Test func answeredQuestionsGetTheirOwnRow() async throws {
        let ask = #"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"q1","name":"AskUserQuestion","input":{"questions":[{"question":"Which name?","header":"Name","options":[{"label":"portal"},{"label":"forms"}],"multiSelect":false},{"question":"New branch?","header":"Branch","options":[{"label":"Yes"},{"label":"No"}],"multiSelect":false}]}}]}}"#
        let answer = result("r1", "q1", extra: #","toolUseResult":{"questions":[],"answers":{"Which name?":"portal"}}"#)
        let u = try write([prompt, bash("a0", "b0", "Check status"), result("r0", "b0"), ask])
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        m.turnLive = true
        await m.refresh()
        // Waiting: the live card asks, no row.
        #expect(!m.rows.contains { if case .question = $0 { true } else { false } })

        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd(); try h.write(contentsOf: Data((answer + "\n").utf8)); try h.close()
        await m.refresh()
        guard let row = m.rows.first(where: { if case .question = $0 { true } else { false } }),
              case .question(let items, true) = m.content(for: row) else { Issue.record("rows: \(m.rows)"); return }
        #expect(items == [.init(question: "Which name?", answer: "portal"), .init(question: "New branch?", answer: nil)])
        // The question closed the step group: the Bash before it is its own group.
        #expect(m.rows.count == 3)
    }

    @Test func answersAreReadFromTheResultTextWithoutToolUseResult() {
        let text = #"Your questions have been answered: "Which name?"="portal", "New branch?"="Yes" selected preview:\nbox. You can now continue with these answers in mind."#
        #expect(Questions.answers(in: text, questions: ["Which name?", "New branch?", "Missing?"]) == ["Which name?": "portal", "New branch?": "Yes"])
    }
}


/// Step groups only a left-out Task list split are one group (ADR 0105): a stopped turn read three pills.
@MainActor
struct GroupsAcrossTaskListsTests {
    @Test func groupsSplitByAHiddenListJoin() async throws {
        func call(_ u: String, _ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","uuid":"\#(u)","message":{"id":"m\#(u)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        func result(_ u: String, _ id: String) -> String {
            #"{"type":"user","uuid":"\#(u)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#
        }
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"Ok do it"},"promptSource":"typed","origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"t1","message":{"id":"mt1","role":"assistant","content":[{"type":"thinking","thinking":"Plan the steps.","signature":"s"}]}}"#,
            call("a1", "c1", "TaskCreate", #"{"subject":"one"}"#), result("r1", "c1"),
            call("a2", "b1", "Bash", #"{"command":"git diff","description":"Show diff"}"#), result("r2", "b1"),
            call("a3", "c2", "TaskUpdate", #"{"taskId":"1","status":"completed"}"#), result("r3", "c2"),
            call("a4", "b2", "Bash", #"{"command":"ls","description":"Inspect untracked files"}"#), result("r4", "b2"),
        ]
        let u = FileManager.default.temporaryDirectory.appending(path: "join-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: u) }
        try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        #expect(m.rows.count == 2)  // the prompt and one group
        guard case .toolRun(let steps, _) = m.rows[1], case .toolRun(let title, _, _) = m.content(for: m.rows[1]) else {
            Issue.record("rows: \(m.rows)"); return
        }
        #expect(steps.count == 3 && title == "Ran 2 commands")

        // While the turn runs, the newest list shows between the groups.
        m.turnLive = true
        #expect(m.rows.count == 4)
    }
}

/// The next step card (ADR 0143): only the last turn's, after its closing message, once the turn is over.
@MainActor
struct NextStepCardTests {
    private func write(_ lines: [String]) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "ns-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        return u
    }
    private func prompt(_ uuid: String, _ parent: String?) -> String {
        let p = parent.map { #","parentUuid":"\#($0)""# } ?? ""
        return #"{"type":"user","uuid":"\#(uuid)"\#(p),"message":{"role":"user","content":"go"},"promptSource":"typed","origin":{"kind":"human"}}"#
    }
    private func tool(_ uuid: String, _ parent: String, _ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","parentUuid":"\#(parent)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    private func result(_ uuid: String, _ parent: String, _ id: String, _ text: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","parentUuid":"\#(parent)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)"}]}}"#
    }
    private func text(_ uuid: String, _ parent: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","parentUuid":"\#(parent)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"text","text":"Done, here is what changed."}]}}"#
    }
    private let ask = #"{"recap":"Changed it.","ask":"Commit it?","actions":[{"label":"Yes, commit"},{"label":"Not yet"}]}"#
    private func turn(_ n: String, after parent: String?) -> [String] {
        [prompt("p\(n)", parent),
         tool("b\(n)", "p\(n)", "bash\(n)", "Bash", #"{"command":"ls"}"#), result("rb\(n)", "b\(n)", "bash\(n)", "ok"),
         tool("w\(n)", "rb\(n)", "wrap\(n)", "mcp__ccd_turn__wrap_up", ask), result("rw\(n)", "w\(n)", "wrap\(n)", "Shown in the next-step box."),
         text("t\(n)", "rw\(n)")]
    }
    private func isCard(_ r: TranscriptRow) -> Bool { if case .nextStep = r { true } else { false } }

    @Test func onlyTheLastTurnsCardShowsAfterItsClosingMessage() async throws {
        let u = try write(turn("1", after: nil) + turn("2", after: "t1"))
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        // Turn 1's stays in its place as a collapsed row (ADR 0143), turn 2's is the card at the end.
        #expect(m.rows.filter(isCard).count == 2)
        #expect(m.rows.firstIndex(where: isCard)! < m.rows.lastIndex { if case .prompt = $0 { true } else { false } }!)
        guard let last = m.rows.last, isCard(last), case .nextStep(let card) = m.content(for: last) else {
            Issue.record("rows: \(m.rows)"); return
        }
        #expect(card.question == "Commit it?")
        // The card stands outside the reply: the reply's bar stays on the closing message.
        #expect(m.groupEnd(of: m.rows.count - 1) == nil)
        #expect(m.groupEnd(of: m.rows.count - 2) == m.rows.count - 2)
        // While a turn runs (the user answered, or Claude is still writing), no card.
        m.turnLive = true
        #expect(m.rows.filter(isCard).count == 1)
        #expect(!isCard(m.rows.last!))
    }

    @Test func theReplysLastRowListsTheFilesItChanged() async throws {
        // ADR 0150: the Edit's lines, on the reply's last row only, once the turn is over.
        let edit = #"{"file_path":"/r/a.ts","old_string":"x\ny\nz","new_string":"x"}"#
        let lines = [prompt("p1", nil),
                     tool("e1", "p1", "edit1", "Edit", edit), result("re1", "e1", "edit1", "ok"),
                     text("t1", "re1")]
        let u = try write(lines)
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        #expect(m.turnChanges(for: m.rows.last!) == [.init(path: "/r/a.ts", added: 0, removed: 2)])
        #expect(m.turnChanges(for: m.rows[1]).isEmpty)
        m.turnLive = true
        #expect(m.turnChanges(for: m.rows.last!).isEmpty)
    }

    @Test func aReplysFilesFollowItsRowsAcrossUpdatesAndRewinds() async throws {
        // Kept across updates (no re-reading while a turn streams), forgotten for the rows that changed.
        let edit = #"{"file_path":"/r/a.ts","old_string":"x\ny\nz","new_string":"x"}"#
        let other = #"{"file_path":"/r/b.ts","old_string":"x","new_string":"x\ny"}"#
        let turn1 = [prompt("p1", nil), tool("e1", "p1", "edit1", "Edit", edit), result("re1", "e1", "edit1", "ok"),
                     text("t1", "re1")]
        let turn2 = [prompt("p2", "t1"), tool("e2", "p2", "edit2", "Edit", edit), result("re2", "e2", "edit2", "ok")]
        let u = try write(turn1 + turn2)
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        m.turnLive = true
        let a = TranscriptModel.TurnChange(path: "/r/a.ts", added: 0, removed: 2)
        let firstEnd = m.rows.firstIndex { if case .assistantMessage = $0 { true } else { false } }!
        #expect(m.turnChanges(for: m.rows[firstEnd]) == [a])
        #expect(m.turnChanges(for: m.rows.last!).isEmpty)  // live

        // Turn 2 goes on: another edit and its closing message, then the turn ends.
        let more = [tool("f2", "re2", "edit3", "Edit", other), result("rf2", "f2", "edit3", "ok"), text("t2", "rf2")]
        try ((turn1 + turn2 + more).joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        await m.refresh()
        #expect(m.turnChanges(for: m.rows[firstEnd]) == [a])
        m.turnLive = false
        #expect(m.turnChanges(for: m.rows.last!) == [a, .init(path: "/r/b.ts", added: 1, removed: 0)])

        // A rewind before turn 2's closing message: its tool row ends the reply now, with the edits before it.
        let closing = m.rows.last!
        m.hide(m.rangeHidden(from: closing))
        #expect(m.turnChanges(for: m.rows.last!) == [a, .init(path: "/r/b.ts", added: 1, removed: 0)])
        m.unhide()
        #expect(m.turnChanges(for: m.rows[m.rows.count - 2]).isEmpty)
        #expect(m.turnChanges(for: m.rows.last!) == [a, .init(path: "/r/b.ts", added: 1, removed: 0)])
    }

    @Test func theFilesAReplyChangedAreReadWithTheOutline() async throws {
        let edit = #"{"file_path":"/r/a.ts","old_string":"x\ny\nz","new_string":"x\nw"}"#
        let multi = #"{"file_path":"/r/b.ts","edits":[{"old_string":"a","new_string":"b"},{"old_string":"c","new_string":"c\nd"}]}"#
        let new = #"{"file_path":"/r/c.ts","content":"1\n2\n3\n"}"#
        func turn(_ n: Int) -> [String] {
            let last = n == 0 ? nil : "t\(n - 1)"
            return [prompt("p\(n)", last),
                    tool("a\(n)", "p\(n)", "ea\(n)", "Edit", edit), result("ra\(n)", "a\(n)", "ea\(n)", "ok"),
                    tool("b\(n)", "ra\(n)", "eb\(n)", "MultiEdit", multi), result("rb\(n)", "b\(n)", "eb\(n)", "ok"),
                    tool("c\(n)", "rb\(n)", "ec\(n)", "Write", new), result("rc\(n)", "c\(n)", "ec\(n)", "ok"),
                    tool("d\(n)", "rc\(n)", "ed\(n)", "Edit", edit), result("rd\(n)", "d\(n)", "ed\(n)", "ok"),
                    text("t\(n)", "rd\(n)")]
        }
        let turns = (0..<12).map(turn)
        let u = try write(turns[..<10].flatMap(\.self))
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        // The rest arrives line by line, as it does live.
        for i in 0..<20 {
            let lines = turns[..<10].flatMap(\.self) + turns[10...].flatMap(\.self).prefix(i + 1)
            try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
            await m.refresh()
        }
        // One that reads each step only when asked.
        let onDemand = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        onDemand.listsChangedFiles = false
        await onDemand.refresh()
        #expect(m.rows == onDemand.rows)
        let expected = onDemand.rows.map { onDemand.turnChanges(for: $0) }
        #expect(expected.filter { !$0.isEmpty } == Array(repeating: [
            .init(path: "/r/a.ts", added: 2, removed: 4), .init(path: "/r/b.ts", added: 2, removed: 1), .init(path: "/r/c.ts", added: 3, removed: 0),
        ], count: 12))

        // Opened again with the outline kept from before, after its file grew: the edits kept with it are read too.
        let grown = try write(turns[..<10].flatMap(\.self))
        defer { try? FileManager.default.removeItem(at: grown) }
        let cache = RecentOutlines()
        let closed = TranscriptModel(sessionID: SessionID("s"), fileURL: grown)
        closed.outlines = cache
        await closed.refresh()
        closed.saveOutline()
        let handle = try FileHandle(forWritingTo: grown)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((turns[10...].flatMap(\.self).joined(separator: "\n") + "\n").utf8))
        try handle.close()
        let reopened = TranscriptModel(sessionID: SessionID("s"), fileURL: grown)
        reopened.outlines = cache
        #expect(cache.bytes > 0)
        await reopened.refresh()
        #expect(cache.bytes == 0)

        // Nothing is read from the file when a row asks.
        try FileManager.default.removeItem(at: u)
        try FileManager.default.removeItem(at: grown)
        #expect(m.rows.map { m.turnChanges(for: $0) } == expected)
        #expect(reopened.rows == m.rows)
        #expect(reopened.rows.map { reopened.turnChanges(for: $0) } == expected)
    }

    @Test func aTurnedDownCallShowsNoCard() async throws {
        var lines = turn("1", after: nil)
        lines[4] = result("rw1", "w1", "wrap1", "Not shown: commit does not hold right now")
        let u = try write(lines)
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        #expect(!m.rows.contains(where: isCard))
    }

    @Test func closingTheCardHidesItUntilALaterTurnEndsWithOne() async throws {
        let u = try write(turn("1", after: nil))
        defer { try? FileManager.default.removeItem(at: u) }
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: u)
        await m.refresh()
        #expect(m.shownNextStep?.answers.first?.label == "Yes, commit")
        m.dismissNextStep()
        #expect(!m.rows.contains(where: isCard))
        #expect(m.shownNextStep == nil)
        await m.refresh()
        #expect(!m.rows.contains(where: isCard))
        // The next turn's card shows again.
        let more = (turn("1", after: nil) + turn("2", after: "t1")).joined(separator: "\n") + "\n"
        try more.write(to: u, atomically: true, encoding: .utf8)
        await m.refresh()
        #expect(m.rows.last.map(isCard) == true)
        #expect(m.shownNextStep != nil)
    }
}
