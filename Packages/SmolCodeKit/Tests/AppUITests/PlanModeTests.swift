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
        #expect(model.modeAndEffortArguments(for: id) == ["--allow-dangerously-skip-permissions", "--permission-mode", "plan"])
        model.notePermissionMode("default", for: id)  // e.g. accepted from the phone
        #expect(!model.isPlanMode(id) && model.modeAndEffortArguments(for: id) == ["--allow-dangerously-skip-permissions"])
    }

    /// The mode and effort picked under the composer before the process starts become flags (ADR 0103); Manual
    /// is `manual` on the command line and `default` on the control channel.
    @Test func pickedModeAndEffortBecomeLaunchFlags() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        await model.setMode(.manual, for: id)
        #expect(model.currentMode(id) == .manual)
        await model.setEffort(.xhigh, for: id)
        defer { UserDefaults.standard.removeObject(forKey: "sessionEfforts") }
        #expect(model.modeAndEffortArguments(for: id)
                == ["--allow-dangerously-skip-permissions", "--permission-mode", "manual", "--effort", "xhigh"])
        await model.cycleMode(for: id)
        #expect(model.currentMode(id) == .acceptEdits)
        #expect(SessionMode(cli: "default") == .manual && SessionMode.manual.cli == "default")
    }

    @Test func thePlanTitleIsItsFirstHeading() {
        let r = ToolPermissionRequest(requestID: "r", ["tool_name": "ExitPlanMode",
                                                     "input": ["plan": "intro\n# Plan: revert `one` JS line\n## Context"]])
        #expect(r.isPlanApproval && r.planTitle == "Plan: revert one JS line")
    }
}
