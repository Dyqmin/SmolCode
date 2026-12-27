import AppCore
import Foundation
import GRDB
import TestFixtures
import Testing
@testable import SessionIndex

private let m = Fixtures.manifest

struct ForkFamiliesTests {
    private func s(_ id: String, root: String?, born: TimeInterval?) -> SessionSummary {
        SessionSummary(id: id, title: id, firstPrompt: nil, cwd: nil, lastActivityAt: nil, entrypointsSeen: nil,
                       cacheTTL: nil, lastResponseAt: nil, lastUsageJSON: nil, rootUuid: root,
                       bornAt: born.map { Date(timeIntervalSince1970: $0) })
    }

    @Test func forksGoUnderTheOldestMemberWhichKeepsItsPlace() {
        // Sidebar order (most recent first): a fork, an unrelated Session, the original, another fork.
        let list = [s("fork-b", root: "r", born: 30), s("other", root: "x", born: 5), s("orig", root: "r", born: 10),
                    s("fork-a", root: "r", born: 20)]
        let families = ForkFamilies.group(list)
        #expect(families.map(\.session.id) == ["other", "orig"])
        #expect(families[1].forks.map(\.id) == ["fork-a", "fork-b"])  // oldest first
        #expect(families[0].forks.isEmpty)
    }

    @Test func nestedSessionsGoUnderTheirParentsFamily() {
        let list = [s("late", root: "l", born: 50), s("child-fork", root: "c", born: 40), s("child", root: "c", born: 30),
                    s("fork", root: "p", born: 20), s("parent", root: "p", born: 10), s("orphan", root: "o", born: 5)]
        // `late` was started by a child: still one level deep. `orphan`'s parent isn't in this list.
        let families = ForkFamilies.group(list, parents: ["child": "fork", "late": "child", "orphan": "elsewhere"])
        #expect(families.map(\.id) == ["parent", "orphan"])
        #expect(families[0].forks.map(\.id) == ["fork"])
        #expect(families[0].children.map(\.id) == ["child", "child-fork", "late"])
        #expect(ForkFamilies.group(list, parents: ["child": "late", "late": "child"]).count == 4)  // a loop hides nobody
    }

    @Test func lonelyForksAndSessionsWithoutRootStayOnTheirOwn() {
        let list = [s("fork", root: "r", born: 30), s("legacy", root: nil, born: nil)]
        #expect(ForkFamilies.group(list).map(\.session.id) == ["fork", "legacy"])
        let noForks = ForkFamilies.group(list).allSatisfy { $0.forks.isEmpty }
        #expect(noForks)
    }
}

struct ForkIndexTests {
    @Test func aForkSharesItsParentsRootAndSearchListsCopiedPromptsOnce() async throws {
        let copy = try ProjectsCopy()
        let parentURL = copy.transcript("basic", cwd: "repoA")
        let parentID = m.sessions["basic"]!
        // A CLI fork: the parent's lines copied under a new ID (sessionId rewritten), then one prompt of its own.
        let forkID = UUID().uuidString.lowercased()
        let copied = try String(contentsOf: parentURL, encoding: .utf8).replacingOccurrences(of: parentID, with: forkID)
        let ownLine = #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"fork-own-1","timestamp":"2026-11-27T12:00:00.000Z","cwd":"\#(m.cwds["repoA"]!)","sessionId":"\#(forkID)","message":{"role":"user","content":"zebracorn follow-up"},"promptSource":"typed","origin":{"kind":"human"}}"#
        try await Task.sleep(for: .milliseconds(20))  // the fork's file is younger
        try Data((copied + ownLine + "\n").utf8).write(to: parentURL.deletingLastPathComponent().appending(path: "\(forkID).jsonl"))

        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let store = indexer.store
        let parent = try #require(try store.session(SessionID(parentID)))
        let fork = try #require(try store.session(SessionID(forkID)))
        #expect(parent.rootUuid != nil && parent.rootUuid == fork.rootUuid)

        let unsorted = try await store.db.read { try SessionIndexStore.unsorted($0, limit: 500) }
        let family = try #require(ForkFamilies.group(unsorted).first { $0.session.id == parentID })
        #expect(family.forks.map(\.id) == [forkID])

        // The parent's first prompt exists in both files with the same uuid: one search hit.
        let firstPrompt = try #require(parent.firstPrompt)
        let word = try #require(firstPrompt.split(separator: " ").first { $0.count > 3 }.map(String.init))
        let hits = try store.searchPrompts(word).filter { $0.text == firstPrompt }
        #expect(hits.count == 1)
        let own = try store.searchPrompts("zebracorn").map(\.sessionId)
        #expect(own == [forkID])
    }

    /// ADR 0176: a fork knows its parent and the prompts it copied; a fork of a fork names the fork, not the original.
    @Test func aForkKnowsItsParentAndWhatItCopied() async throws {
        let copy = try ProjectsCopy()
        let parentURL = copy.transcript("basic", cwd: "repoA")
        let folder = parentURL.deletingLastPathComponent()
        let parentID = m.sessions["basic"]!
        func ownLine(_ session: String, _ uuid: String) -> String {
            #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"\#(uuid)","timestamp":"2026-11-27T12:00:00.000Z","cwd":"\#(m.cwds["repoA"]!)","sessionId":"\#(session)","message":{"role":"user","content":"follow-up \#(uuid)"},"promptSource":"typed","origin":{"kind":"human"}}"#
        }
        // A fork of the parent, then a fork of that fork, each with one prompt of its own (files born in that order).
        let parentText = try String(contentsOf: parentURL, encoding: .utf8)
        let forkID = UUID().uuidString.lowercased(), grandID = UUID().uuidString.lowercased()
        try await Task.sleep(for: .milliseconds(20))
        let forkText = parentText.replacingOccurrences(of: parentID, with: forkID) + ownLine(forkID, "fork-own-1") + "\n"
        try Data(forkText.utf8).write(to: folder.appending(path: "\(forkID).jsonl"))
        try await Task.sleep(for: .milliseconds(20))
        let grandText = forkText.replacingOccurrences(of: forkID, with: grandID) + ownLine(grandID, "grand-own-1") + "\n"
        try Data(grandText.utf8).write(to: folder.appending(path: "\(grandID).jsonl"))

        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let store = indexer.store

        #expect(try store.forkOrigin(of: SessionID(parentID)) == nil)
        let fork = try #require(try store.forkOrigin(of: SessionID(forkID)))
        #expect(fork.parent == SessionID(parentID))
        #expect(!fork.copiedPrompts.isEmpty && !fork.copiedPrompts.contains("fork-own-1"))
        let grand = try #require(try store.forkOrigin(of: SessionID(grandID)))
        #expect(grand.parent == SessionID(forkID))
        #expect(grand.copiedPrompts.contains("fork-own-1") && !grand.copiedPrompts.contains("grand-own-1"))
    }
}

/// Side chats (ADR 0074): forks whose first own message carries the side chat reminder.
struct SideChatIndexTests {
    /// Writes a fork of the "basic" fixture: its copied lines, then `own` lines.
    private func fork(_ copy: ProjectsCopy, own: [String]) throws -> (parentID: String, forkID: String, lastParentUuid: String) {
        let parentURL = copy.transcript("basic", cwd: "repoA")
        let parentID = m.sessions["basic"]!
        let text = try String(contentsOf: parentURL, encoding: .utf8)
        let uuids = text.split(separator: "\n").compactMap { line -> String? in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["uuid"] as? String
        }
        let last = try #require(uuids.last)
        let forkID = UUID().uuidString.lowercased()
        let copied = text.replacingOccurrences(of: parentID, with: forkID)
        let lines = own.map { $0.replacingOccurrences(of: "FORK", with: forkID).replacingOccurrences(of: "LAST", with: last) }
        try Data((copied + lines.joined(separator: "\n") + "\n").utf8)
            .write(to: parentURL.deletingLastPathComponent().appending(path: "\(forkID).jsonl"))
        return (parentID, forkID, last)
    }

    private func index(_ copy: ProjectsCopy) async throws -> SessionIndexStore {
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        return indexer.store
    }

    @Test func aSideChatIsHiddenFromTheSidebarAndKnowsWhereItBranched() async throws {
        let copy = try ProjectsCopy()
        let reminder = "<system-reminder>\\nThe user forked this session at this point to ask something on the side.\\n</system-reminder>\\n\\n\\nbtw what is X?"
        let (parentID, forkID, last) = try fork(copy, own: [
            #"{"type":"custom-title","customTitle":"Side chat","sessionId":"FORK"}"#,
            #"{"parentUuid":"LAST","isSidechain":false,"type":"user","uuid":"side-1","timestamp":"2026-11-29T12:00:00.000Z","cwd":"\#(m.cwds["repoA"]!)","sessionId":"FORK","message":{"role":"user","content":"\#(reminder)"},"promptSource":"sdk","origin":{"kind":"human"}}"#,
            #"{"type":"custom-title","customTitle":"btw: what is X?","sessionId":"FORK"}"#,
        ])
        let store = try await index(copy)
        let side = try #require(try store.session(SessionID(forkID)))
        #expect(side.isSideChat)
        #expect(side.sideChatBranchUuid == last)

        let unsorted = try await store.db.read { try SessionIndexStore.unsorted($0, limit: 500) }
        #expect(!unsorted.contains { $0.id == forkID })
        let family = try #require(ForkFamilies.group(unsorted).first { $0.session.id == parentID })
        #expect(family.forks.isEmpty)
        let searchable = try await store.db.read { try SessionIndexStore.searchableSessions($0) }
        #expect(!searchable.contains { $0.id == forkID })

        let root = try #require(side.rootUuid)
        let chats = try await store.db.read { try SessionIndexStore.sideChats($0, rootUuid: root) }
        #expect(chats.map(\.id) == [forkID])
        #expect(chats.first?.question == "what is X?")
    }

    @Test func anUnusedSideChatIsHiddenAndAPlainForkIsNot() async throws {
        let copy = try ProjectsCopy()
        let (_, unused, _) = try fork(copy, own: [#"{"type":"custom-title","customTitle":"Side chat","sessionId":"FORK"}"#])
        let (_, plain, _) = try fork(copy, own: [
            #"{"parentUuid":"LAST","isSidechain":false,"type":"user","uuid":"plain-1","timestamp":"2026-11-29T12:00:00.000Z","cwd":"\#(m.cwds["repoA"]!)","sessionId":"FORK","message":{"role":"user","content":"carry on"},"promptSource":"typed","origin":{"kind":"human"}}"#,
        ])
        let store = try await index(copy)
        let u = try #require(try store.session(SessionID(unused)))
        #expect(u.isSideChat && u.sideChatBranchUuid == nil)
        let p = try #require(try store.session(SessionID(plain)))
        #expect(!p.isSideChat)
    }
}
