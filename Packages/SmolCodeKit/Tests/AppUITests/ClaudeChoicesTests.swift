import AppCore
import Foundation
import Runners
import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI

/// What's picked for a Session has to show, and to be what its process does.
@MainActor
struct ClaudeChoicesTests {
    private func makeModel() throws -> (AppModel, ManyLauncher, SessionID, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "choices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = ManyLauncher()
        model.harnesses.claude.launcher = launcher
        return (model, launcher, model.startNewSession(folder: root), root)
    }

    @Test func aModelPickedLaterShows() async throws {
        let (model, _, id, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.processes.start(id)  // no draft any more
        let changed = Mutex(false)
        withObservationTracking { _ = model.harnesses.claude.pickedModel(id) } onChange: { changed.withLock { $0 = true } }
        model.harnesses.claude.storeSessionModel("opus", for: id)
        #expect(model.harnesses.claude.pickedModel(id) == "opus" && changed.withLock { $0 })
        await model.services.pool.shutdownAll()
    }
}
