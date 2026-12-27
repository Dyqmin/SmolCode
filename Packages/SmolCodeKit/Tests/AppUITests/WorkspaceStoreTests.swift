import AppCore
import Foundation
import Layouts
import Observation
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// The sidebar's store by itself (ADR 0232).
@MainActor
struct WorkspaceStoreTests {
    @MainActor private final class Seen { var sidebars: [Int64?] = [], shown: [Int64?] = [] }

    private func make(_ index: SessionIndexStore, _ defaults: UserDefaults, seen: Seen = Seen()) -> WorkspaceStore {
        weak var made: WorkspaceStore?
        let store = WorkspaceStore(store: index, defaults: defaults, motion: MotionSettings(), pool: { nil }, sidebarChanged: {
            seen.sidebars.append($0.workspaceId)
            seen.shown.append(made?.currentID)
        }, readFailed: { Issue.record($0) })
        made = store
        return store
    }

    /// Callers read the new Workspace right after a switch, and what's told of it finds the sidebar already replaced (ADR 0167).
    @Test func aSwitchIsReadAtOnceAndTheSidebarIsReplacedBeforeOthersHearOfIt() throws {
        let index = try SessionIndexStore(), seen = Seen(), store = make(index, MemoryDefaults(), seen: seen)
        let a = try store.create(name: "A", repos: ["/code/a"]).id!
        #expect(store.currentID == a && store.sidebar.sections.count == 1)
        let b = try store.create(name: "B", repos: []).id!
        #expect(store.current?.name == "B" && store.sidebar.sections.isEmpty)
        store.switchTo(index: store.index(of: a))
        #expect(store.currentID == a)
        #expect(seen.sidebars == [a, b, a] && seen.shown == seen.sidebars)
        try store.delete(a)
        #expect(store.currentID == b)
    }

    /// The keys are the ones the app has always used.
    @Test func theNextLaunchGoesOnWhereThisOneWas() throws {
        let index = try SessionIndexStore(), defaults = MemoryDefaults(), store = make(index, defaults)
        let a = try store.create(name: "A", repos: ["/code/a"]).id!
        let b = try store.create(name: "B", repos: []).id!
        store.switchTo(a)
        let section = try #require(store.sidebar.sections.first?.id)
        store.setSectionExpanded(section, false)
        #expect(defaults.object(forKey: "selectedWorkspaceId") as? Int64 == a)
        #expect(defaults.array(forKey: "sectionsCollapsed") as? [Int64] == [section])
        #expect(Set((defaults.dictionary(forKey: "workspaceRecency") as? [String: Date] ?? [:]).keys) == ["\(a)", "\(b)"])

        let next = make(index, defaults)
        #expect(next.sectionsCollapsed == [section] && next.recency == store.recency)
        next.start()
        #expect(next.currentID == a && !next.showsRows(of: section))
        next.setSectionExpanded(section, true)
        #expect(make(index, defaults).sectionsCollapsed.isEmpty)
    }

    @Observable @MainActor final class Selection { var id: SessionID? }

    /// Every row asks this, so an open family's mustn't be drawn again with each selection.
    @Test func onlyACollapsedFamilyObservesTheSelection() throws {
        func session(_ id: String) -> SessionSummary {
            SessionSummary(id: id, title: id, firstPrompt: nil, cwd: nil, lastActivityAt: nil, entrypointsSeen: nil,
                           cacheTTL: nil, lastResponseAt: nil, lastUsageJSON: nil, rootUuid: nil, bornAt: nil)
        }
        let store = make(try SessionIndexStore(), MemoryDefaults()), selection = Selection()
        let family = SessionFamily(session: session("a"), forks: [session("fork")])
        func redraws(selecting id: String) -> Bool {
            let changed = Flag()
            _ = withObservationTracking { store.forksExpanded(family, selected: selection.id) } onChange: { changed.set() }
            selection.id = SessionID(id)
            return changed.isSet
        }
        #expect(!redraws(selecting: "fork"))
        store.setForksExpanded(SessionID("a"), false)
        #expect(store.forksExpanded(family, selected: selection.id))  // its fork is selected
        #expect(redraws(selecting: "a"))
        #expect(!store.forksExpanded(family, selected: selection.id))
    }
}

/// Set from an observation's `onChange`, which may run anywhere.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
