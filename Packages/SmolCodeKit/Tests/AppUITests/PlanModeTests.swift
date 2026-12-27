import AppCore
import CommandSystem
import Foundation
@testable import Runners
import TestFixtures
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
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        #expect(!model.plans.isPlanMode(id))
        await model.plans.command("", in: id)
        #expect(model.plans.isPlanMode(id))
        #expect(model.harnesses.claude.modeAndEffortArguments(for: id) == ["--allow-dangerously-skip-permissions", "--permission-mode", "plan"])
        model.harnesses.claude.modeReported("default", of: id)  // e.g. accepted from the phone
        #expect(!model.plans.isPlanMode(id) && model.harnesses.claude.modeAndEffortArguments(for: id) == ["--allow-dangerously-skip-permissions"])
    }

    /// The mode and effort picked under the composer before the process starts become flags (ADR 0103); Manual
    /// is `manual` on the command line and `default` on the control channel.
    @Test func pickedModeAndEffortBecomeLaunchFlags() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        await model.setMode(.manual, for: id)
        #expect(model.currentMode(id) == .manual)
        await model.harnesses.claude.setEffort(.xhigh, for: id)
        #expect(model.harnesses.claude.modeAndEffortArguments(for: id)
                == ["--allow-dangerously-skip-permissions", "--permission-mode", "manual", "--effort", "xhigh"])
        await model.cycleMode(for: id)
        #expect(model.currentMode(id) == .acceptEdits)
        #expect(SessionMode(cli: "default") == .manual && SessionMode.manual.cli == "default")
    }

    /// Bypass holds only for the Session it was picked in (ADR 0183): no other Session starts in it, also not from a last
    /// pick saved by an earlier version, and ⇧⇥ never lands on it.
    @Test func bypassStaysInItsSession() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "bypass-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let defaults = MemoryDefaults()
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: defaults)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        await model.setMode(.acceptEdits, for: id)
        await model.setMode(.bypass, for: id)
        #expect(model.currentMode(id) == .bypass)
        #expect(model.harnesses.claude.modeAndEffortArguments(for: id).contains(["--permission-mode", "bypassPermissions"]))

        let older = SessionID(UUID().uuidString)  // no mode of its own
        #expect(model.currentMode(older) == .acceptEdits)
        model.newSession(in: FileManager.default.temporaryDirectory)
        let new = try #require(model.selectedSessionID)
        #expect(new != id && model.currentMode(new) == .acceptEdits)

        defaults.set("bypass", forKey: "newSessionMode")
        #expect(model.harnesses.claude.newSessionMode == nil && model.currentMode(older) == nil)
        #expect(!model.harnesses.claude.modeAndEffortArguments(for: older).contains("--permission-mode"))

        await model.cycleMode(for: id)
        #expect(model.currentMode(id) == .auto)
        for _ in SessionMode.allCases {
            await model.cycleMode(for: id)
            #expect(model.currentMode(id) != .bypass)
        }
    }

    /// The terminal starts in the mode the menu shows, with the bypass option only in Bypass (ADR 0165): the TUI
    /// shows a Bypass warning whenever the option is passed.
    @Test func terminalStartsInTheShownModeWithBypassOnlyInBypass() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "term-mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        await model.setMode(.manual, for: id)
        let manual = model.terminals.launchArguments(for: id)
        #expect(!manual.contains("--allow-dangerously-skip-permissions"))
        #expect(manual.contains(["--permission-mode", "manual"]))
        await model.setMode(.bypass, for: id)
        let bypass = model.terminals.launchArguments(for: id)
        #expect(bypass.contains("--allow-dangerously-skip-permissions"))
        #expect(bypass.contains(["--permission-mode", "bypassPermissions"]))
        // Headless keeps the option on every start: it switches to Bypass over the control channel.
        #expect(model.harnesses.claude.modeAndEffortArguments(for: id).first == "--allow-dangerously-skip-permissions")
    }

    /// A side chat starts in its Session's mode (ADR 0074), except Plan: there, the mode the Session left.
    @Test func sideChatsInheritTheSessionsMode() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "side-mode-\(UUID().uuidString)")
        var paths = AppPaths.standard
        paths.support = support
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        model.newSession(in: FileManager.default.temporaryDirectory)
        let id = try #require(model.selectedSessionID)
        #expect(model.harnesses.claude.sideChatMode(of: id) == nil)
        await model.setMode(.auto, for: id)
        #expect(model.harnesses.claude.sideChatMode(of: id) == .auto)
        await model.harnesses.claude.setPlanMode(true, for: id)
        #expect(model.harnesses.claude.sideChatMode(of: id) == .auto)
    }

    /// Claude Code's plan is a request that waits: each answer is a decision on it, in the turn.
    @Test(.timeLimit(.minutes(1))) func claudesPlanIsAnsweredOnItsRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "plan-answer-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = ManyLauncher()
        model.harnesses.claude.launcher = launcher
        let id = model.startNewSession(folder: root)
        await model.setMode(.acceptEdits, for: id)
        await model.plans.command("Add hello", in: id)
        #expect(model.plans.choices(in: id)?.modes == [.auto])  // it goes back to Accept edits by itself
        let answers: [(PlanAnswer, JSONValue)] = [
            (.revise("Shorter"), ["behavior": "deny", "message": "Shorter"]),
            (.reject, ["behavior": "deny", "message": "The user rejected the plan."]),
            (.accept(then: nil), ["behavior": "allow", "updatedInput": ["plan": "# P"],
                                  "updatedPermissions": [["type": "setMode", "mode": "acceptEdits", "destination": "session"]]]),
            (.accept(then: .auto), ["behavior": "allow", "updatedInput": ["plan": "# P"],
                                    "updatedPermissions": [["type": "setMode", "mode": "auto", "destination": "session"]]]),
        ]
        for (n, (answer, expected)) in answers.enumerated() {
            launcher.connection(id)?.emit(##"{"type":"control_request","request_id":"p\##(n)","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"# P"},"tool_use_id":"t\##(n)"}}"##)
            for _ in 0..<600 where model.plans.pending(in: id)?.id != "p\(n)" { try await Task.sleep(for: .milliseconds(5)) }
            let plan = try #require(model.plans.pending(in: id))
            #expect(plan == ProposedPlan(id: "p\(n)", text: "# P") && model.attention.state(of: id) == .needsYou)
            await model.plans.answer(answer, to: plan, in: id)
            let written = (launcher.connection(id)?.written ?? []).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            let sent = written.last { $0["response"]?["request_id"]?.stringValue == "p\(n)" }?["response"]?["response"]
            #expect(sent == expected, "\(answer)")
            #expect(model.plans.pending(in: id) == nil)
        }
        #expect(launcher.prompts(id) == ["Add hello"])  // no message
        await model.services.pool.shutdownAll()
    }

    /// Accepting goes back to the mode before, however plan mode was turned on.
    @Test func theModeBeforeAPlanIsKept() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "plan-before-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let claude = model.harnesses.claude, id = model.startNewSession(folder: root)
        #expect(claude.modeAfterPlan(of: id) == .manual && model.plans.choices(in: id)?.modes == [.auto, .acceptEdits])
        await model.setMode(.auto, for: id)
        await model.setMode(.plan, for: id)
        #expect(claude.modeAfterPlan(of: id) == .auto && model.plans.choices(in: id)?.modes == [])
        #expect(model.plans.choices(in: id)?.acceptSummary.hasPrefix("Start, in Auto.") == true)
        let child = SessionID("child")
        claude.inherit(from: id, to: child, as: .nested(model: nil, effort: nil, mode: nil))
        #expect(claude.isPlanMode(child) && claude.modeAfterPlan(of: child) == .auto)
        // Another mode picked meanwhile isn't undone by a later plan.
        await model.setMode(.acceptEdits, for: id)
        await model.setMode(.plan, for: id)
        #expect(claude.modeAfterPlan(of: id) == .acceptEdits)
        // Claude turns it on itself: only the CLI's reports say so.
        let other = SessionID("other")
        claude.modeReported("auto", of: other)
        claude.modeReported("plan", of: other)
        #expect(claude.modeAfterPlan(of: other) == .auto)
    }

    @Test func thePlanTitleIsItsFirstHeading() {
        let r = ToolPermissionRequest(requestID: "r", ["tool_name": "ExitPlanMode",
                                                     "input": ["plan": "intro\n# Plan: revert `one` JS line\n## Context"]])
        #expect(r.plan?.title == "Plan: revert one JS line")
    }
}

/// Plan usage offers a refresh only when its reading is stale (ADR 0103).
@MainActor
struct PlanUsageStalenessTests {
    @Test func freshReadingsHideTheRefresh() {
        let now = Date()
        let fresh = PlanLimits(windows: [.init(length: 18000, utilization: 0.1, resetsAt: now.addingTimeInterval(3600)),
                                         .init(length: 604_800, utilization: 0.2, resetsAt: now.addingTimeInterval(86400))], observedAt: now.addingTimeInterval(-60))
        #expect(!PlanUsageCard.isStale(fresh, now: now))
        #expect(PlanUsageCard.isStale(nil, now: now))
        var old = fresh
        old.observedAt = now.addingTimeInterval(-PlanUsageCard.staleAfter - 1)
        #expect(PlanUsageCard.isStale(old, now: now))
        var reset = fresh
        reset.windows[0].resetsAt = now.addingTimeInterval(-1)
        #expect(PlanUsageCard.isStale(reset, now: now))
    }
}
