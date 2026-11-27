import AppCore
import Foundation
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
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: cwd)
        let id = try #require(model.selectedSessionID)
        defer { UserDefaults.standard.removeObject(forKey: "sessionModels") }

        await model.showContextReport()
        guard case .context(let report)? = model.nativeReport else {
            Issue.record("no context report: \(model.processStatus ?? "")"); return
        }
        print("E2E context total=\(report["totalTokens"]?.doubleValue ?? -1) max=\(report["maxTokens"]?.doubleValue ?? -1)")
        #expect((report["totalTokens"]?.doubleValue ?? 0) > 0)
        let categories = report["categories"]?.arrayValue ?? []
        #expect(categories.count > 0)

        await model.switchModel(to: "haiku")
        #expect(model.processStatus == nil, "\(model.processStatus ?? "")")
        #expect(model.launchArguments(for: id).prefix(2) == ["--model", "haiku"])

        await model.services.pool.shutdownAll()
        #expect(try await model.services.supervisor.audit { $0 == id }.isEmpty)
    }
}
