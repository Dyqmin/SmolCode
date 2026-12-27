import AppCore
import Foundation
import TestFixtures
import Testing
@testable import AppUI

/// Opt-in (`E2E_BUILTINS_CWD=<scratch folder>`): `/context` and `/model` through the app's own code path on a
/// new Session. Neither calls the API and no prompt is sent, so no JSONL is written; purge the folder anyway.
@MainActor
struct NativeBuiltInsEndToEndTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_BUILTINS_CWD"] != nil), .timeLimit(.minutes(2)))
    func contextAndModel() async throws {
        let cwd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["E2E_BUILTINS_CWD"]!)
        let support = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)

        await model.showContextReport()
        guard case .context(let report)? = model.usage.report else {
            Issue.record("no context report: \(model.processStatus ?? "")"); return
        }
        print("E2E context total=\(report.total) max=\(report.window)")
        #expect(report.total > 0 && report.window > 0 && !report.categories.isEmpty)

        await model.switchModel(to: "haiku")
        #expect(model.processStatus == nil, "\(model.processStatus ?? "")")
        #expect(model.harnesses.claude.launchArguments(for: id, terminal: false).prefix(2) == ["--model", "haiku"])

        await model.services.pool.shutdownAll()
        #expect(try await model.services.supervisor.audit { $0 == id }.isEmpty)
    }

    /// `/plan` before the process starts, then off and on while it runs: `--permission-mode plan` at the start,
    /// then `set_permission_mode` (ADR 0072). No prompt is sent.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["E2E_BUILTINS_CWD"] != nil), .timeLimit(.minutes(2)))
    func planModeToggles() async throws {
        let cwd = URL(fileURLWithPath: ProcessInfo.processInfo.environment["E2E_BUILTINS_CWD"]!)
        let support = FileManager.default.temporaryDirectory.appending(path: "e2e-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)

        await model.plans.command("", in: id)
        #expect(model.plans.isPlanMode(id))
        #expect(model.harnesses.claude.launchArguments(for: id, terminal: false).contains("plan"))
        await model.showContextReport()  // starts the process in plan mode
        await model.plans.command("", in: id)
        #expect(model.processStatus == nil, "\(model.processStatus ?? "")")
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.runtime(for: id)?.permissionMode == "default")
        #expect(!model.plans.isPlanMode(id))
        await model.plans.command("", in: id)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.runtime(for: id)?.permissionMode == "plan")

        await model.services.pool.shutdownAll()
        #expect(try await model.services.supervisor.audit { $0 == id }.isEmpty)
    }
}
