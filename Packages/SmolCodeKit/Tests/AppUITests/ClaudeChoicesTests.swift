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

    /// Turned off before the process answered to turning on: that answer mustn't bring back the link, nor keep the process for good.
    @Test(.timeLimit(.minutes(1))) func remoteControlTurnedOffMeanwhileStaysOff() async throws {
        let (model, launcher, id, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await model.processes.start(id)
        func requests() -> [String] {
            (launcher.connection(id)?.written ?? []).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
                .filter { $0["request"]?["subtype"] == "remote_control" }.compactMap { $0["request_id"]?.stringValue }
        }
        func answer(_ i: Int, _ body: String) {
            launcher.connection(id)?.emit(#"{"type":"control_response","response":{"subtype":"success","request_id":"\#(requests()[i])","response":\#(body)}}"#)
        }
        let on = Task { await model.remoteControl.set(true, for: id) }
        while requests().isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        let off = Task { await model.remoteControl.set(false, for: id) }
        while requests().count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        answer(0, #"{"session_url":"https://claude.ai/code/x","connect_url":"https://claude.ai/code/x","environment_id":"e"}"#)
        await on.value
        answer(1, "{}")
        await off.value
        #expect(model.remoteControl.links[id] == nil && !model.services.pool.pinned.contains(id) && model.remoteControl.wanted.isEmpty)
        await model.services.pool.shutdownAll()
    }
}
