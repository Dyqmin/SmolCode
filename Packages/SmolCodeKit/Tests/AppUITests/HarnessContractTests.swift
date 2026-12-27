import AppCore
import Foundation
import Runners
import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// What shared code relies on, for every harness (ADRs 0222, 0223). A new harness is tested here without a line added.
@MainActor
struct HarnessContractTests {
    private func makeModel(codex: Bool = true, _ defaults: UserDefaults = MemoryDefaults()) throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "harness-\(UUID().uuidString)")
        let home = root.appending(path: "codex")
        try FileManager.default.createDirectory(at: codex ? home : root, withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: home)
        return (try AppModel(paths: paths, inMemoryIndex: true, defaults: defaults), root)
    }

    @Test(arguments: Harness.allCases) func aPickHoldsForItsSessionAndStartsTheNextOne(_ harness: Harness) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = model.startNewSession(folder: root)
        model.setDraftHarness(harness, for: first)
        let driver = model.driver(of: first), auto = SessionMode.auto
        await model.setMode(auto, for: first)
        await driver.pickModel("m1", for: first)
        #expect(driver.modes.contains(auto) && driver.mode(of: first) == auto)
        model.commitDraft(first)
        #expect(driver.pickedModel(first) == "m1")
        // The next one starts with it, and what's picked there stays there.
        let second = model.startNewSession(folder: root)
        #expect(model.harness(of: second) == harness && driver.mode(of: second) == auto)
        await model.setMode(.manual, for: second)
        await model.setMode(.bypass, for: second)
        await driver.pickModel("m2", for: second)
        model.commitDraft(second)
        #expect(driver.mode(of: first) == auto && driver.pickedModel(first) == "m1" && driver.pickedModel(second) == "m2")
        // Bypass is never the start of another Session (ADR 0183).
        #expect(driver.mode(of: model.startNewSession(folder: root)) == .manual)
    }

    @Test(arguments: Harness.allCases) func aSideChatTakesOverItsSessionsPicks(_ harness: Harness) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = model.startNewSession(folder: root), child = SessionID("child")
        model.setDraftHarness(harness, for: parent)
        let driver = model.driver(of: parent)
        await driver.pickModel("m1", for: parent)
        await model.setMode(.auto, for: parent)
        model.commitDraft(parent)
        model.harnesses.set(harness, of: child)
        driver.inherit(from: parent, to: child, as: .sideChat)
        #expect(driver.pickedModel(child) == "m1" && driver.mode(of: child) == .auto)
    }

    /// By the folder it's in, so no harness can claim another's file, whatever it's called.
    @Test func eachTranscriptBelongsToOneHarness() throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let harnesses = model.harnesses, thread = "01a2b2ff-0000-7000-8000-000000000001"
        let claude = root.appending(path: "projects/folder"), codex = root.appending(path: "codex")
        let rollout = codex.appending(path: "sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(thread).jsonl")
        #expect(harnesses.sessionID(ofFile: claude.appending(path: "abc.jsonl")) == SessionID("abc"))
        #expect(harnesses.sessionID(ofFile: rollout) == SessionID(thread))
        harnesses.codex.threads[thread] = SessionID("ours")
        #expect(harnesses.sessionID(ofFile: rollout) == SessionID("ours"))
        // The watcher's name for it: the real path, not the one through /var.
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: rollout)
        let real = URL(fileURLWithPath: try #require(realpath(rollout.path, nil).map { p in defer { free(p) }; return String(cString: p) }))
        #expect(real.path != rollout.path && harnesses.sessionID(ofFile: real) == SessionID("ours"))
        // What isn't a transcript, and files of neither.
        for file in [codex.appending(path: "session_index.jsonl"), codex.appending(path: "abc.jsonl"), claude.appending(path: "notes.txt"),
                     root.appending(path: "abc.jsonl"), root.appending(path: "projects-old/abc.jsonl")] {
            #expect(harnesses.sessionID(ofFile: file) == nil, "\(file.lastPathComponent)")
        }
        for file in [claude.appending(path: "abc.jsonl"), rollout, codex.appending(path: "abc.jsonl")] {
            #expect(Harness.allCases.filter { harnesses.driver($0).owns(file) }.count == 1)
        }
    }

    /// What `/` offers and what the harness can do come from the same place (ADR 0232): nothing is offered that no part of the driver does.
    @Test(arguments: Harness.allCases) func onlyWhatItHasIsOffered(_ harness: Harness) async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = model.startNewSession(folder: root)
        model.setDraftHarness(harness, for: id)
        let driver = model.driver(of: id), offered = driver.commands(of: id).entries.map(\.handler)
        #expect(offered.contains(.nativeView(.context)) == (driver.contextReport != nil))
        #expect(offered.contains(.nativeView(.mcp)) == (driver.connectors != nil))
        #expect(offered.contains(.terminalFallback) == (driver.terminal != nil))
        #expect(offered.contains(.intent(.planMode)) == (driver.planMode != nil))
        #expect(model.hasTerminal(id) == (driver.terminal != nil) && model.hasContextReport(id) == (driver.contextReport != nil))
        // Without the part it's said, not skipped, and nothing starts.
        if driver.contextReport == nil {
            await model.showContextReport()
            #expect(model.processStatus == "Couldn't read the context: not available for \(harness.agentName) yet." && model.runtimes.isEmpty)
        }
        if driver.terminal == nil {
            #expect(model.terminals.launchArguments(for: id).isEmpty)
            await model.terminals.open(id)
            #expect(model.processStatus?.hasPrefix("Couldn't open the terminal") == true && model.terminals.runners.isEmpty && model.isDraft(id))
        }
    }

    @Test func aHarnessThatIsntSetUpAnyMoreIsntOffered() throws {
        let defaults = MemoryDefaults()
        let (with, first) = try makeModel(defaults)
        let (without, second) = try makeModel(codex: false, defaults)
        defer { for r in [first, second] { try? FileManager.default.removeItem(at: r) } }
        with.harnesses.lastPicked = .codex
        #expect(with.harnesses.available == [.claudeCode, .codex] && with.harnesses.lastPicked == .codex)
        #expect(without.harnesses.available == [.claudeCode] && without.harnesses.lastPicked == .claudeCode)
    }
}
