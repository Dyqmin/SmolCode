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
                       dirty: false, cacheTTL: nil, lastResponseAt: nil, lastUsageJSON: nil, rootUuid: root,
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

        let indexer = SessionIndexer(store: try SessionIndexStore(), projectsRoot: copy.projects)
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
}
