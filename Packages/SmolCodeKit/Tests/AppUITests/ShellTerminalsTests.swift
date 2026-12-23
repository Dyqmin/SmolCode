import AppCore
import Foundation
import Runners
import TestFixtures
import Testing
@testable import AppUI

/// A Session's terminals in the side pane (ADR 0197). Nothing shows them here, so no shell starts.
@MainActor struct ShellTerminalsTests {
    private func withModel(_ body: (AppModel, URL) throws -> Void) throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "terminals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try body(AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                          inMemoryIndex: true, defaults: MemoryDefaults()), support)
    }

    @Test func numbersStayAndAreReused() {
        var t = ShellTerminals()
        let all = (0..<4).map { _ in ShellTerminal(folder: URL(fileURLWithPath: "/tmp")) { _, _ in throw CancellationError() } }
        for terminal in all.prefix(3) { t.add(terminal) }
        #expect(all.prefix(3).map { t.title(of: $0.id) } == ["Terminal", "Terminal 2", "Terminal 3"])
        t.show(all[1].id)
        t.remove(all[1].id)
        #expect(t.active == all[2].id && t.title(of: all[2].id) == "Terminal 3")
        t.add(all[3])
        #expect(t.title(of: all[3].id) == "Terminal 2")
    }

    @Test func theShortcutStartsShowsAndHidesOne() throws {
        try withModel { model, folder in
            model.startNewSession(folder: folder)
            model.toggleShellTerminal()
            #expect(model.shellTerminalShown && model.selectedShellTerminals?.list.count == 1)
            model.toggleShellTerminal()
            #expect(!model.toggles.sidePane.isOpen && model.selectedShellTerminals?.list.count == 1)
            model.toggleShellTerminal()
            #expect(model.shellTerminalShown && model.selectedShellTerminals?.list.count == 1)
        }
    }

    @Test func closingTheLastOneClosesTheTab() throws {
        try withModel { model, folder in
            model.startNewSession(folder: folder)
            model.toggles.sidePane.show(.filesPanel)
            model.newShellTerminal(); model.newShellTerminal()
            let list = try #require(model.selectedShellTerminals?.list)
            model.closeShellTerminal(list[1])
            #expect(model.shellTerminalShown && model.selectedShellTerminals?.active == list[0].id)
            model.closeShellTerminal(list[0])
            #expect(model.selectedShellTerminals == nil && model.toggles.sidePane.tabs == [.filesPanel])
        }
    }

    @Test func choosingASessionStartsNothingAndARunningOneKeepsItsTab() throws {
        try withModel { model, folder in
            let a = model.startNewSession(folder: folder)
            model.commitDraft(a)
            model.newShellTerminal()
            let b = model.startNewSession(folder: folder)
            #expect(model.shellTerminalShown && model.shellTerminals[b] == nil)
            model.toggles.sidePane.close(.shellTerminal)
            #expect(!model.toggles.sidePane.isOpen)
            model.select(a)
            #expect(!model.toggles.sidePane.isOpen && model.toggles.sidePane.tabs == [.shellTerminal])
        }
    }

    @Test func aNewSessionLeftBeforeItsFirstPromptEndsItsTerminals() throws {
        try withModel { model, folder in
            let a = model.startNewSession(folder: folder)
            model.newShellTerminal()
            #expect(model.shellTerminalOpen(in: folder))
            model.startNewSession(folder: folder)
            #expect(model.shellTerminals[a] == nil && !model.shellTerminalOpen(in: folder))
        }
    }
}
