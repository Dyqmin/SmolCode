import AppCore
import Foundation
import Runners
import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// `/usage` is answered in the Session and for the login it was asked for, wherever the user is by then (ADR 0232).
@MainActor
struct UsageReportTests {
    private static let reply = "Current session: 7% used · resets Nov 28 at 2am (UTC)"
    private static func line(_ text: String) -> String {
        #"{"type":"assistant","message":{"id":"x","model":"<synthetic>","content":[{"type":"text","text":"\#(text)"}]}}"#
    }
    private struct FailingLauncher: HeadlessLaunching {
        struct Failure: Error {}
        func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection { throw Failure() }
    }

    private func makeModel() throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "usage-report-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "codex"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        return (try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults()), root)
    }

    @Test(.timeLimit(.minutes(1))) func theReplyIsForTheLoginThatWasAsked() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let launcher = InMemoryLauncher()
        model.harnesses.claude.launcher = launcher
        let asked = model.startNewSession(folder: root)
        model.setDraftHarness(.claudeCode, for: asked)
        await model.showUsageReport()
        #expect(launcher.connection.written.contains { $0.contains("/usage") })
        // The user goes on in a Codex Session before it's answered.
        let other = model.startNewSession(folder: root)
        model.setDraftHarness(.codex, for: other)
        #expect(model.planUsageKey == AccountKey(.codex))
        launcher.connection.emit(Self.line(Self.reply))
        for _ in 0..<400 where model.usage.report == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard case .usage(Self.reply)? = model.usage.report else { Issue.record("no report"); return }
        #expect(model.usage.limits[AccountKey(.claudeCode)]?.windows.first?.utilization == 0.07)
        #expect(model.usage.limits[AccountKey(.codex)] == nil)
        await model.services.pool.shutdownAll()
    }

    /// One that didn't go out isn't answered by the next local command's reply.
    @Test func aFailedOneWaitsForNothing() async throws {
        let (model, root) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        model.harnesses.claude.launcher = FailingLauncher()
        let id = model.startNewSession(folder: root)
        model.setDraftHarness(.claudeCode, for: id)
        await model.showUsageReport()
        model.handle(.localReply(id, Self.reply))
        #expect(model.usage.report == nil && model.usage.limits.isEmpty)
    }

    @Test func onlyTheSessionThatWasAskedAnswers() {
        let usage = UsageStore(defaults: MemoryDefaults()), a = SessionID("a"), b = SessionID("b")
        usage.ask(a, of: AccountKey(.claudeCode, account: 4))
        usage.received(localReply: Self.reply, from: b)
        #expect(usage.report == nil && usage.limits.isEmpty)
        usage.received(localReply: Self.reply, from: a)
        #expect(usage.report != nil && Array(usage.limits.keys) == [AccountKey(.claudeCode, account: 4)])
        // Once.
        usage.report = nil
        usage.received(localReply: Self.reply, from: a)
        #expect(usage.report == nil)
    }

    @Test func contextWindowsAreKept() {
        let defaults = MemoryDefaults(), usage = UsageStore(defaults: defaults)
        usage.learn(contextWindows: ["m": 200_000, "n": 0])
        usage.learn(contextWindows: ["o": 1_000_000])
        #expect(UsageStore(defaults: defaults).contextWindows == ["m": 200_000, "o": 1_000_000])
    }
}
