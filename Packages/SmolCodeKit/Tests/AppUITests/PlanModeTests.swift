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

    /// The terminal starts in the mode the menu shows, with the bypass option only in Bypass (ADR 0165): the TUI
    /// shows a Bypass warning whenever the option is passed.
    @Test func terminalStartsInTheShownModeWithBypassOnlyInBypass() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "term-mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        await model.setMode(.manual, for: id)
        let manual = model.terminalLaunchArguments(for: id)
        #expect(!manual.contains("--allow-dangerously-skip-permissions"))
        #expect(manual.contains(["--permission-mode", "manual"]))
        await model.setMode(.bypass, for: id)
        let bypass = model.terminalLaunchArguments(for: id)
        #expect(bypass.contains("--allow-dangerously-skip-permissions"))
        #expect(bypass.contains(["--permission-mode", "bypassPermissions"]))
        await model.setMode(.manual, for: id)  // leave the picked-last mode as the other tests expect
        // Headless keeps the option on every start: it switches to Bypass over the control channel.
        #expect(model.modeAndEffortArguments(for: id).first == "--allow-dangerously-skip-permissions")
    }

    /// A side chat starts in its Session's mode (ADR 0074), except Plan: there, the mode the Session left.
    @Test func sideChatsInheritTheSessionsMode() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "side-mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        #expect(model.sideChatMode(of: id) == nil)
        await model.setMode(.auto, for: id)
        #expect(model.sideChatMode(of: id) == .auto)
        await model.setPlanMode(true, for: id)
        #expect(model.sideChatMode(of: id) == .auto)
    }

    @Test func thePlanTitleIsItsFirstHeading() {
        let r = ToolPermissionRequest(requestID: "r", ["tool_name": "ExitPlanMode",
                                                     "input": ["plan": "intro\n# Plan: revert `one` JS line\n## Context"]])
        #expect(r.isPlanApproval && r.planTitle == "Plan: revert one JS line")
    }
}

/// Plan usage offers a refresh only when its reading is stale (ADR 0103).
@MainActor
struct PlanUsageStalenessTests {
    @Test func freshReadingsHideTheRefresh() {
        let now = Date()
        let fresh = PlanLimits(fiveHour: .init(utilization: 0.1, resetsAt: now.addingTimeInterval(3600)),
                               weekly: .init(utilization: 0.2, resetsAt: now.addingTimeInterval(86400)), observedAt: now.addingTimeInterval(-60))
        #expect(!PlanUsageCard.isStale(fresh, now: now))
        #expect(PlanUsageCard.isStale(nil, now: now))
        var old = fresh
        old.observedAt = now.addingTimeInterval(-PlanUsageCard.staleAfter - 1)
        #expect(PlanUsageCard.isStale(old, now: now))
        var reset = fresh
        reset.fiveHour?.resetsAt = now.addingTimeInterval(-1)
        #expect(PlanUsageCard.isStale(reset, now: now))
    }
}
