import AppCore
import AppKit
import Foundation
import Layouts
import SessionIndex
import SwiftUI
import TestFixtures
import Testing
@testable import AppUI

/// Dragging a Section by its header in the real sidebar (ADR 0209), in a window off screen that gets its own mouse events.
@MainActor
@Suite(.serialized)
struct SectionReorderTests {
    @MainActor private final class Stage {
        let model: AppModel
        let window: NSWindow
        var ids: [Int64] { model.workspaces.sidebar.sections.map(\.id) }

        init() async throws {
            let support = FileManager.default.temporaryDirectory.appending(path: "reorder-\(UUID().uuidString)")
            model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
            let ws = try model.store.createWorkspace(name: "W", repos: ["/code/a", "/code/b", "/code/c", "/code/d"]).id!
            window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 280, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            model.workspaces.switchTo(ws)
            try await wait { self.ids.count == 4 }
            window.contentView = NSHostingView(rootView: SessionListView().environment(model))
            window.orderBack(nil)
            try await wait { self.ids.allSatisfy { self.top(of: $0) != nil } }
            try await Task.sleep(for: .milliseconds(200))
        }

        func wait(_ done: () -> Bool) async throws {
            for _ in 0..<150 where !done() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done())
        }

        /// A header's top edge, from the window's top.
        func top(of id: Int64) -> CGFloat? {
            guard let view = model.workspaces.sectionReorder.headers[id]?.view, view.window === window else { return nil }
            return 700 - view.convert(view.bounds, to: nil).maxY
        }

        func mouse(_ type: NSEvent.EventType, y: CGFloat) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 80, y: 700 - y), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }

        /// Presses a header's middle and moves it by `distance`, without letting go.
        func drag(_ id: Int64, by distance: CGFloat) async throws -> CGFloat {
            let y = try #require(top(of: id)) + 16
            mouse(.leftMouseDown, y: y)
            for step in 1...10 {
                mouse(.leftMouseDragged, y: y + distance * CGFloat(step) / 10)
                try await Task.sleep(for: .milliseconds(10))
            }
            return y + distance
        }
    }

    @Test func aSectionDraggedByItsHeaderLandsWhereTheOthersMadeRoom() async throws {
        let stage = try await Stage()
        defer { stage.window.close() }
        let ids = stage.ids, reorder = stage.model.workspaces.sectionReorder
        // Every Section is open (empty ones say so in a row), so they're further apart than folded ones.
        let place = try #require(stage.top(of: ids[2]))
        let end = try await stage.drag(ids[2], by: -80)
        #expect(reorder.lifted == ids[2])
        #expect(reorder.order == [ids[2], ids[0], ids[1], ids[3]])
        #expect(stage.ids == ids)  // nothing really moves before the drop
        try await Task.sleep(for: .milliseconds(600))
        // Folded around the place it was lifted from, 36 pt apart, with the gap where it goes.
        for (id, slot) in [(ids[0], 1), (ids[1], 2), (ids[3], 3)] {
            #expect(abs(try #require(stage.top(of: id)) - (place + CGFloat(slot - 2) * 36)) < 1)
        }
        stage.mouse(.leftMouseUp, y: end)
        try await stage.wait { !reorder.isActive }
        #expect(stage.ids == [ids[2], ids[0], ids[1], ids[3]])
        #expect(try stage.model.store.sections(of: stage.model.workspaces.currentID!).map(\.id) == stage.ids)
        #expect(reorder.folded.isEmpty && reorder.inset == 0)
    }

    @Test func aClickStillCollapses() async throws {
        let stage = try await Stage()
        defer { stage.window.close() }
        let id = stage.ids[1]
        let y = try #require(stage.top(of: id)) + 16
        stage.mouse(.leftMouseDown, y: y)
        stage.mouse(.leftMouseUp, y: y)
        try await stage.wait { stage.model.workspaces.sectionsCollapsed.contains(id) }
        #expect(!stage.model.workspaces.sectionReorder.isActive)
    }
}
