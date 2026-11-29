import AppCore
import CommandSystem
import Foundation
@testable import Runners
import Testing
@testable import AppUI

@MainActor
struct PlanModeTests {
    @Test func slashPlanIsNative() {
        #expect(BuiltInCommands.native["plan"] == .intent(.planMode))
    }

    @Test func planModeBeforeTheProcessStartsAddsTheFlag() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "plan-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        #expect(!model.isPlanMode(id))
        await model.planCommand(args: "")
        #expect(model.isPlanMode(id))
        #expect(model.permissionArguments(for: id) == ["--permission-mode", "plan"])
        model.notePermissionMode("default", for: id)  // e.g. accepted from the phone
        #expect(!model.isPlanMode(id) && model.permissionArguments(for: id).isEmpty)
    }

    @Test func thePlanTitleIsItsFirstHeading() {
        let r = ToolPermissionRequest(requestID: "r", ["tool_name": "ExitPlanMode",
                                                     "input": ["plan": "intro\n# Plan: revert `one` JS line\n## Context"]])
        #expect(r.isPlanApproval && r.planTitle == "Plan: revert one JS line")
    }
}
