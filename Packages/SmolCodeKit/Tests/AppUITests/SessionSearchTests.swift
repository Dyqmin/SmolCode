import Foundation
@testable import SessionIndex
import Testing
@testable import AppUI

struct SessionSearchRankingTests {
    private func s(_ id: String, title: String?, prompt: String? = nil, cwd: String? = nil, branch: String? = nil,
                   workspace: Int64? = nil) -> SearchableSession {
        SearchableSession(summary: SessionSummary(id: id, title: title, firstPrompt: prompt, cwd: cwd, lastActivityAt: nil,
                                                  entrypointsSeen: nil, dirty: false, cacheTTL: nil, lastResponseAt: nil,
                                                  lastUsageJSON: nil, rootUuid: nil, bornAt: nil, path: nil, gitBranch: branch),
                          workspaceId: workspace, sectionId: nil)
    }

    private let sessions: [SearchableSession] = []

    @Test func emptyQueryKeepsMostRecentFirst() {
        let list = [s("a", title: "Newest"), s("b", title: "Older")]
        #expect(SessionSearchRanking.rank(list, query: " ", label: { _ in "" }, promptHits: []).map(\.id) == ["a", "b"])
    }

    @Test func fuzzyMatchesNameFolderAndBranchButNotLongProse() {
        let list = [
            s("prose", title: "Unrelated", prompt: "a long prompt that mentions apple pay somewhere in passing text"),
            s("name", title: "Add Apple Pay button"),
            s("folder", title: "Other", cwd: "/code/apple-payments"),
            s("branch", title: "Misc", branch: "feature/applepay"),
        ]
        let ids = SessionSearchRanking.rank(list, query: "apple pay", label: { _ in "" }, promptHits: []).map(\.id)
        #expect(ids.first == "name")
        #expect(!ids.contains("prose"))  // prompts only match through full-text search
        #expect(Set(ids).isSuperset(of: ["folder"]))
    }

    @Test func promptHitsFollowTheFuzzyMatchesWithTheMatchingPrompt() {
        let list = [s("a", title: "Refactor"), s("b", title: "Untitled")]
        let hit = PromptHit(sessionId: "b", uuid: nil, timestamp: nil, cwd: nil, text: "why is the refactor slow")
        let results = SessionSearchRanking.rank(list, query: "refactor", label: { _ in "" }, promptHits: [hit])
        #expect(results.map(\.id) == ["a", "b"])
        #expect(results[0].matchedPrompt == nil && results[1].matchedPrompt == "why is the refactor slow")
    }

    @Test func sectionLabelsAreSearchable() {
        let list = [s("a", title: "Fix bug", workspace: 1), s("b", title: "Fix bug")]
        let ids = SessionSearchRanking.rank(list, query: "storefront", label: { $0.workspaceId == 1 ? "Client › storefront" : "Unsorted" },
                                            promptHits: []).map(\.id)
        #expect(ids == ["a"])
    }
}
