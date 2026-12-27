import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// The sidebar's frozen order: newest first at launch, later arrivals on top, nothing else moves.
@MainActor
struct SidebarOrderTests {
    private func s(_ id: String) -> SessionSummary {
        SessionSummary(id: id, title: id, firstPrompt: nil, cwd: nil, lastActivityAt: nil, entrypointsSeen: nil,
                       cacheTTL: nil, lastResponseAt: nil, lastUsageJSON: nil, rootUuid: nil, bornAt: nil)
    }

    @Test func launchKeepsTheQueryOrderAndArrivalsGoOnTop() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "order-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        // The index lists newest activity first.
        #expect(model.attention.ordered([s("c"), s("b"), s("a")]).map(\.id) == ["c", "b", "a"])
        // A new Session goes on top; one that gets newer activity keeps its place.
        #expect(model.attention.ordered([s("d"), s("a"), s("c"), s("b")]).map(\.id) == ["d", "c", "b", "a"])
        // Two arriving at once keep their own order, above the rest.
        #expect(model.attention.ordered([s("f"), s("e"), s("d"), s("c"), s("b"), s("a")]).map(\.id) == ["f", "e", "d", "c", "b", "a"])
    }
}
