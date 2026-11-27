import AppCore
import Foundation
import Testing
@testable import Runners

struct PlanLimitsTests {
    /// The payload as `claude -p` 2.1.332 sent it (cli-facts, "Plan limits").
    @Test func readsBothWindowsFromARateLimitEvent() throws {
        let line = #"{"status":"allowed","resetsAt":1795807800,"rateLimitType":"five_hour","overageStatus":"allowed","overageResetsAt":1796083200,"isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":1795807800,"status":"allowed"},"seven_day":{"utilization":0.15,"resetsAt":1795993200,"status":"allowed"}}}"#
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        let limits = try #require(PlanLimits(rateLimitInfo: info, at: Date(timeIntervalSince1970: 1)))
        #expect(limits.fiveHour == .init(utilization: 0.1, resetsAt: Date(timeIntervalSince1970: 1795807800)))
        #expect(limits.weekly?.utilization == 0.15)
        #expect(limits.observedAt == Date(timeIntervalSince1970: 1))
    }

    @Test func unknownShapesGiveNothing() throws {
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"status":"allowed"}"#.utf8))
        #expect(PlanLimits(rateLimitInfo: info) == nil)
        #expect(PlanLimits(rateLimitInfo: .null) == nil)
    }
}
