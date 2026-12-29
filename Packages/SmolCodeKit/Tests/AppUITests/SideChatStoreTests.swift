import AppCore
import Foundation
import Layouts
import ReadModel
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// Side chats and whose they are (ADRs 0074, 0232): a question belongs to the Session it was asked in, whatever is selected or closed since.
@MainActor
struct SideChatStoreTests {
    /// The app around the store.
    @MainActor final class App {
        var selected: SessionID? = a
        var selectionReads = 0
        var canStart = true
        var files: [SessionID: URL] = [:]
        /// Runs when a Session's file is asked for.
        var onFile: () -> Void = {}
        var forks: [SessionID: SessionID] = [:]
        var sent: [(id: SessionID, prompt: String)] = []
        var titles: [SessionID: String] = [:]
        var message: String?
        /// The process takes until this is called to start.
        var processStarts: CheckedContinuation<Void, Never>?
        var waits = false

        let index: SessionIndexStore
        let pane = ToggleState(defaults: MemoryDefaults(), remembering: [.sidePane]).sidePane
        let harnesses = HarnessRegistry(defaults: MemoryDefaults(), paths: AppPaths(claudeProjects: folder, support: folder), accounts: [], threads: [:])
        private(set) lazy var store = SideChatStore(
            store: index, indexer: SessionIndexer(store: index, sources: []), pane: pane,
            needs: .init(selected: { [unowned self] in selectionReads += 1; return selected }, canStart: { [unowned self] _ in canStart },
                         fork: { [unowned self] in forks[$0] = $1; return true },
                         send: { [unowned self] id, prompt, _ in
                             if waits { await withCheckedContinuation { processStarts = $0 } }
                             sent.append((id, prompt))
                             return true
                         },
                         rename: { [unowned self] in titles[$0] = $1 }, runtime: { _ in nil },
                         driver: { [unowned self] _ in harnesses.driver(.claudeCode) },
                         transcriptFile: { [unowned self] in onFile(); return files[$0] }, lastRow: { _ in 7 }, wasStopped: { _, _ in false },
                         show: { [unowned self] in message = $0 }))

        init() throws { index = try SessionIndexStore() }
    }

    private static let folder = FileManager.default.temporaryDirectory.appending(path: "no-side-chats")
    nonisolated private static let a = SessionID("aaaaaaaa-0000-0000-0000-000000000000"), b = SessionID("bbbbbbbb-0000-0000-0000-000000000000")

    private func eventually(_ what: Comment, _ done: () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(done(), what)
    }

    @Test func aQuestionGoesToTheSessionItWasAskedIn() async throws {
        let app = try App(), chats = app.store
        chats.askAbout("that part")
        #expect(chats.waitingQuote == "that part" && chats.focusRequest == 2 && app.pane.isShown(.sideChat))
        let field = try #require(chats.field)
        #expect(field == SideChatDraft(parent: Self.a, chat: nil))
        app.selected = Self.b  // before it's even taken up
        app.pane.close(.sideChat)
        chats.quote("another")
        await chats.ask(" Why? ", from: field)

        let sent = try #require(app.sent.first), id = sent.id
        #expect(app.forks == [id: Self.a] && chats.parents == [id: Self.a] && app.titles == [id: "btw: Why?"])
        #expect(sent.prompt.hasPrefix(SideChatMarker.reminder) && sent.prompt.contains("that part") && !sent.prompt.contains("another"))
        #expect(chats.items.isEmpty && chats.openID == nil && !app.pane.isOpen)  // nothing of it shows in the other Session
        #expect(chats.waitingQuote == "another")
        app.selected = Self.a
        #expect(chats.items == [SideChatItem(id: id, question: "Why?", anchor: 7)] && chats.openID == id && chats.waitingQuote == nil)
    }

    @Test func aQuestionThatWaitsForItsProcessSurvivesItsTabAndTheSelection() async throws {
        let app = try App(), chats = app.store
        app.waits = true
        let asking = Task { await chats.btw("Why?", in: Self.a) }
        try await eventually("it waits") { app.processStarts != nil }
        let id = try #require(chats.openID)
        chats.closeTab(id)
        chats.panelClosed()
        app.selected = Self.b
        app.processStarts?.resume()
        await asking.value
        #expect(app.sent.map(\.id) == [id] && app.titles[id] == "btw: Why?" && chats.parents[id] == Self.a)
        app.selected = Self.a
        #expect(chats.openID == nil && chats.withoutTab.map(\.id) == [id])
        app.waits = false
        chats.show(id)
        let field = try #require(chats.field)
        #expect(field.chat == id)
        await chats.ask("And then?", from: field)
        #expect(app.sent.last?.id == id && app.sent.last?.prompt == "And then?" && app.forks.count == 1)
    }

    @Test func aSessionThatCantBeForkedHasNoSideChats() async throws {
        let app = try App(), chats = app.store
        app.canStart = false
        await chats.btw("Why?", in: Self.a)
        #expect(app.message?.hasPrefix("Couldn't start a side chat") == true && app.sent.isEmpty && chats.parents.isEmpty)
    }

    /// The bar draws the tab until the pane is gone, also when another Session is selected meanwhile.
    @Test func theLastTabStaysWhileThePaneSlidesOut() async throws {
        let app = try App(), chats = app.store
        for tab in app.pane.tabs { app.pane.close(tab) }
        await chats.btw("Why?", in: Self.a)
        let id = try #require(chats.openID), field = try #require(chats.field)
        chats.setDraft("half a", for: field)
        chats.closeTab(id)
        #expect(!app.pane.isOpen && chats.tabs[Self.a]?.tabs.map(\.id) == [id] && chats.draft(for: field).isEmpty)
        app.selected = Self.b
        chats.panelClosed()
        #expect(chats.tabs[Self.a] == nil)
        // Opened again before it was out: it stays.
        app.selected = Self.a
        chats.show(id)
        chats.closeTab(id)
        chats.show(id)
        chats.panelClosed()
        #expect(chats.tabs[Self.a]?.active == id)
    }

    @Test func aRewindsCutMovesTheMarkersOfItsSessionOnly() async throws {
        let app = try App(), chats = app.store
        await chats.btw("Why?", in: Self.a)
        await chats.btw("How?", in: Self.b)
        chats.transcriptCut(at: 5, of: Self.a)
        #expect(chats.items.map(\.anchor) == [4])
        app.selected = Self.b
        #expect(chats.items.map(\.anchor) == [7])
    }

    /// Branch points are looked up off the main thread, as places in one file.
    @Test func branchPointsOfASessionLeftMeanwhileArentShown() async throws {
        let app = try App(), chats = app.store
        let file = FileManager.default.temporaryDirectory.appending(path: "side-chats-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let line = #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","timestamp":"2026-11-28T09:00:00.000Z","sessionId":"s","message":{"role":"user","content":"One"}}"#
        try (line + "\n").write(to: file, atomically: true, encoding: .utf8)
        app.files = [Self.a: file]
        try await app.index.db.write { db in
            for (id, isSide) in [(Self.a, false), (SessionID("side"), true)] {
                var r = SessionRecord(id: id.rawValue, path: "/none/\(id.rawValue).jsonl", encodedFolder: "none", size: 0, inode: 0, mtime: .now, readOffset: 0,
                                      lastSeenOffset: 0, dirty: false, relocated: false)
                r.rootUuid = "u1"
                r.isSideChat = isSide
                r.sideChatBranchUuid = isSide ? "u1" : nil
                r.title = isSide ? "btw: Why?" : nil
                try r.insert(db)
            }
        }
        chats.follow(root: "u1")
        var reads: Int?
        app.onFile = {  // the user goes on while it's read
            app.onFile = {}
            app.selected = Self.b
            reads = app.selectionReads
        }
        // Once it's read, it looks who is selected.
        try await eventually("the lookup is over") { reads.map { app.selectionReads > $0 } == true }
        app.selected = Self.a
        #expect(chats.items.isEmpty)
        chats.selectionChanged(to: try app.index.session(Self.a))
        try await eventually("they're found for the Session that's shown") { chats.items == [SideChatItem(id: SessionID("side"), question: "Why?", anchor: 0)] }
        #expect(chats.isSideChat(SessionID("side")) && !chats.isSideChat(Self.a))
    }
}
