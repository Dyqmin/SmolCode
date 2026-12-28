import AppCore
import Foundation
import Layouts
import Observation
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// Attention is read through closures (`AttentionSignals`): it still has to follow what's behind them (ADR 0232).
@MainActor
struct AttentionStoreTests {
    @Observable @MainActor final class Signals {
        var runtimes: [SessionID: SessionRuntime] = [:]
        var starting: Set<SessionID> = []
        var goals: Set<SessionID> = []
        var selected: SessionID?
        @ObservationIgnored var active = false
    }

    private static let id = SessionID("11111111-2222-3333-4444-555555555555")

    private func runtime(_ id: SessionID = id) -> SessionRuntime {
        let dir = FileManager.default.temporaryDirectory
        let lock = FileSessionLock(locksDirectory: dir, registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
        return SessionRuntime(sessionID: id, cwd: dir, runner: HeadlessRunner(launcher: InMemoryLauncher(), lock: lock))
    }

    private func make(_ s: Signals) throws -> AttentionStore {
        let index = try SessionIndexStore()
        let workspaces = WorkspaceStore(store: index, defaults: MemoryDefaults(), motion: MotionSettings(), pool: { nil },
                                        sidebarChanged: { _ in }, readFailed: { Issue.record($0) })
        return AttentionStore(store: index, workspaces: workspaces, activity: ActivityMonitor(), nested: NestedSessionsModel(store: index),
                              signals: AttentionSignals(runtimes: { s.runtimes }, terminalCenter: { nil }, terminals: { [] },
                                                        starting: { s.starting }, goalNeedsUser: { s.goals.contains($0) },
                                                        foundPlans: { [] }, sideChatParents: { [:] }, selected: { s.selected }, appIsActive: { s.active }))
    }

    private func eventually(_ what: Comment, _ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done(), what)
    }

    @Test func whoNeedsYouFollowsEverySignalChangeAfterChange() async throws {
        let s = Signals(), store = try make(s), rt = runtime()
        store.start()
        #expect(store.needsYou.isEmpty)
        rt.unreviewed = true
        s.runtimes[Self.id] = rt
        try await eventually("a finished turn") { store.state(of: Self.id) == .doneUnreviewed }
        s.goals.insert(Self.id)
        try await eventually("a goal that waits") { store.needsYou == [Self.id] }
        #expect(store.needsYouElsewhere == 1 && store.nextNeedingYou == Self.id)
        s.starting.insert(Self.id)
        try await eventually("a prompt on its way") { store.needsYou.isEmpty }
        s.starting = []
        try await eventually("it waits again") { store.needsYou == [Self.id] }
        rt.unreviewed = false  // behind the closure's value, not the closure's own
        try await eventually("looked at") { store.needsYou.isEmpty }
    }

    /// Views read `needsYou` so as not to be drawn again with every change of what's behind it.
    @Test func whoNeedsYouStaysQuietWhileItIsTheSame() throws {
        let s = Signals(), store = try make(s), changed = Flag()
        store.update()
        withObservationTracking { _ = (store.needsYou, store.needsYouElsewhere) } onChange: { changed.set() }
        s.runtimes[Self.id] = runtime()
        s.selected = Self.id
        s.starting.insert(Self.id)
        store.update()
        #expect(store.state(of: Self.id) == .working && !changed.isSet)
    }

    /// A turn that starts or ends draws its own row again, not every row.
    @Test func aRowObservesOnlyItsOwnState() throws {
        let s = Signals(), store = try make(s), other = SessionID("other"), mine = Flag(), others = Flag()
        store.update()
        withObservationTracking { _ = store.shownState(of: Self.id) } onChange: { mine.set() }
        withObservationTracking { _ = store.shownState(of: other) } onChange: { others.set() }
        s.starting.insert(Self.id)
        store.update()
        #expect(mine.isSet && !others.isSet)
        #expect(store.shownState(of: Self.id) == .working && store.shownState(of: other) == .idle)
        s.starting = []
        store.update()
        #expect(store.shownState(of: Self.id) == .idle)
    }

    /// The list is sorted again when a state changes, and not when an update changes none.
    @Test func theListFollowsTheStates() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "rows-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "projects/-code-a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in ["1", "2", "3"] {
            let line = #"{"type":"user","uuid":"u\#(id)","sessionId":"\#(id)","cwd":"/code/a","timestamp":"2026-12-26T10:0\#(id):00.000Z","message":{"role":"user","content":"Hi"}}"#
            try Data((line + "\n").utf8).write(to: folder.appending(path: "\(id).jsonl"))
        }
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let workspace = try model.store.createWorkspace(name: "W", repos: ["/code/a"]).id!
        try model.store.setMembership(.folders, of: workspace)
        await model.indexInBackground()
        model.workspaces.switchTo(workspace)
        try await eventually("the Sessions") { model.workspaces.sidebar.sections.first?.sessions.count == 3 }
        let attention = model.attention
        func rows() -> [String] { attention.families(model.workspaces.sidebar.sections[0].sessions).map(\.id) }
        func redraws(_ change: () -> Void) -> Bool {
            let changed = Flag()
            withObservationTracking { _ = rows() } onChange: { changed.set() }
            change()
            attention.update()
            return changed.isSet
        }
        #expect(rows() == ["3", "2", "1"])
        #expect(redraws { model.activity.setReported([SessionID("3")], of: .codex) } && rows() == ["3", "2", "1"])
        #expect(!redraws {})
        #expect(redraws { model.activity.setReported([], of: .codex) } && attention.shownState(of: SessionID("3")) == .doneUnreviewed)
        #expect(redraws { model.activity.setReported([SessionID("1")], of: .codex) } && rows() == ["1", "3", "2"])
        // Under another one, it moves nothing.
        var nested = NestedSessionRecord(id: "n", parentId: "3", toolUseId: nil, kind: .asked, state: .started, title: "N", name: "n", createdAt: Date())
        nested.childId = "2"
        model.nested.save(nested)
        #expect(rows() == ["1", "3"])
        #expect(redraws { model.activity.setReported([SessionID("1"), SessionID("2")], of: .codex) } && rows() == ["1", "3"])
    }

    @Test func aTurnThatEndsWhileYouLookIsReviewed() throws {
        let s = Signals(), store = try make(s), rt = runtime()
        rt.unreviewed = true
        s.runtimes[Self.id] = rt
        s.selected = Self.id
        store.update()
        #expect(rt.unreviewed && store.state(of: Self.id) == .doneUnreviewed)  // the app is in the background
        s.active = true
        #expect(store.state(of: Self.id) == .idle)
        store.update()
        #expect(!rt.unreviewed)
    }

    /// "Re-sort by Recent Activity" changes nothing else a view observes, so the list has to observe the order itself.
    @Test func aResortDrawsTheListAgain() throws {
        let store = try make(Signals()), changed = Flag()
        withObservationTracking { _ = store.ordered([]) } onChange: { changed.set() }
        store.resort()
        #expect(changed.isSet)
    }

    /// What the app passes in: reading a state observes each signal of its own.
    @Test func theAppsSignalsAreObserved() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "attention-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        let id = Self.id, chat = SessionID("chat"), rt = runtime()
        func observes(_ change: () -> Void) -> Bool {
            let changed = Flag()
            withObservationTracking { _ = model.attention.state(of: id) } onChange: { changed.set() }
            change()
            return changed.isSet
        }
        #expect(observes { model.processes.add(rt) })
        #expect(observes { model.prompts.show(starting: .init(text: "x"), in: id) })
        #expect(model.attention.isTurnLive(id) && model.isTurnLive(id))
        #expect(observes { model.prompts.show(starting: nil, in: id) })
        #expect(observes { model.sideChats.started(chat, of: id, question: "?") })
        #expect(observes { rt.unreviewed = true })
        #expect(model.attention.state(of: id) == .doneUnreviewed)
        #expect(observes { model.startNewSession(folder: nil) })  // the selection
        #expect(observes { model.goals[id] = SessionGoal(objective: "x", state: .paused(reason: nil, needsUser: true)) })
        #expect(model.attention.state(of: id) == .needsYou)
        rt.unreviewed = false
        #expect(observes { _ = try? model.workspaces.create(name: "W", repos: []) })  // the sidebar's blocked Sessions
    }
}
