import AppCore
import Foundation
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// Whose limits are kept and shown (ADR 0227).
@MainActor
struct PlanUsageTests {
    private func reading(_ five: Double, week: Double? = nil, resets: TimeInterval = 3600) -> PlanLimits {
        let now = Date()
        return PlanLimits(windows: [.init(length: 18000, utilization: five, resetsAt: now + resets)]
            + (week.map { [.init(length: 604_800, utilization: $0, resetsAt: now + 86400)] } ?? []), observedAt: now)
    }
    private func makeModel(_ defaults: UserDefaults = MemoryDefaults()) throws -> AppModel {
        let support = FileManager.default.temporaryDirectory.appending(path: "plan-usage-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: support.appending(path: "codex/sessions"), withIntermediateDirectories: true)
        return try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support, codexHome: support.appending(path: "codex")),
                            inMemoryIndex: true, defaults: defaults)
    }

    @Test func eachHarnessKeepsItsOwnAndTheSelectedSessionDecides() throws {
        let defaults = MemoryDefaults()
        let model = try makeModel(defaults)
        let id = model.startNewSession(folder: nil)
        model.setDraftHarness(.claudeCode, for: id)
        model.handle(.planLimitsLearned(id, reading(0.1)))
        #expect(model.planUsageTitle(model.planUsageKey) == "Plan usage · Claude Code")
        model.setDraftHarness(.codex, for: id)
        #expect(model.usage.limits[model.planUsageKey] == nil)
        model.handle(.planLimitsLearned(id, reading(0.7)))
        #expect(model.planUsageTitle(model.planUsageKey) == "Plan usage · Codex")
        #expect(model.usage.limits[model.planUsageKey]?.windows[0].utilization == 0.7)
        #expect(model.usage.limits[AccountKey(.claudeCode)]?.windows[0].utilization == 0.1)
        // Nothing selected: the harness picked last.
        let next = try makeModel(defaults)
        #expect(next.selectedSessionID == nil)
        next.harnesses.lastPicked = .codex
        #expect(next.planUsageKey == AccountKey(.codex))
    }

    @Test func readingsAreKeptAndOldOnesAreClaudeCodes() throws {
        let defaults = MemoryDefaults()
        let old = try JSONEncoder().encode(reading(0.3))
        defaults.set(["1": old, "4": old], forKey: "planLimitsByAccount")
        let model = try makeModel(defaults)
        #expect(Set(model.usage.limits.keys) == [AccountKey(.claudeCode), AccountKey(.claudeCode, account: 4)])
        model.usage.learn(reading(0.5), of: AccountKey(.codex))
        #expect(try makeModel(defaults).usage.limits.count == 3)
    }

    @Test func theLimitClosestToItsEndIsWarnedAbout() {
        let now = Date()
        #expect(LimitReading.warning(reading(0.84, week: 0.5), now: now) == nil)
        #expect(LimitReading.warning(reading(0.86, week: 0.91), now: now)?.short == "Week")
        #expect(LimitReading.warning(reading(0.99, resets: -1), now: now) == nil)  // it has reset since
        #expect(LimitReading.warning(nil, now: now) == nil)
    }

    @Test func windowsAreNamedByTheirLength() {
        #expect([18000, 604_800, 30 * 86400, 3600].map { LimitReading.names($0).short } == ["5h", "Week", "30d", "1h"])
        #expect(LimitReading.all(nil, now: Date()).map(\.reset) == ["Not read yet", "Not read yet"])
    }
}
