import AppCore
import Foundation
import Runners
import TestFixtures
import Testing
@testable import AppUI

/// A Runner whose process "is alive" and idle; records shutdowns.
@MainActor
private final class IdleRunner: SessionRunner {
    let capabilities: StrategyCapabilities = []
    let state = AsyncStream<RunnerState> { _ in }
    var currentState: RunnerState = .idle
    let lastActivity = ContinuousClock.now
    var sessionID: SessionID?
    var shutdowns = 0
    func start(_ launch: SessionLaunch, cwd: URL) async throws { sessionID = launch.sessionID }
    func send(_ prompt: String) async throws { currentState = .running }
    func interrupt() async throws {}
    func shutdown() async { shutdowns += 1; currentState = .exited(status: 0) }
}

@MainActor
struct LeaveWorkspaceTests {
    @Test func leavingAWorkspaceOffersToStopItsIdleProcessesAndOnlyStopsOnYes() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "leave-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        await model.indexInBackground()
        let m = Fixtures.manifest
        let a = try model.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        let b = try model.createWorkspace(name: "B", repos: [m.cwds["repoB"]!])
        // Sessions are in a Workspace only once imported (ADR 0049).
        let sectionA = try #require(try model.store.sections(of: a.id!).first?.id)
        for key in ["basic", "compaction"] { model.moveSession(SessionID(m.sessions[key]!), toSection: sectionA) }
        model.switchWorkspace(a.id!)
        #expect(model.leftBehind == nil)

        let idle = IdleRunner(), busy = IdleRunner()
        try await model.services.pool.start(idle, .resume(SessionID(m.sessions["basic"]!)), cwd: support)
        try await model.services.pool.start(busy, .resume(SessionID(m.sessions["compaction"]!)), cwd: support)
        try await busy.send("x")  // a running turn is never offered

        model.switchWorkspace(b.id!)
        #expect(model.leftBehind?.workspaceName == "A")
        #expect(model.leftBehind?.sessions == [SessionID(m.sessions["basic"]!)])
        #expect(idle.shutdowns == 0)  // nothing stops without a yes

        model.keepLeftBehind()
        #expect(model.leftBehind == nil && idle.shutdowns == 0)

        model.switchWorkspace(a.id!)
        model.switchWorkspace(b.id!)
        await model.stopLeftBehind()
        #expect(idle.shutdowns == 1 && busy.shutdowns == 0)
        #expect(model.services.pool.runner(for: SessionID(m.sessions["basic"]!)) == nil)
    }
}
