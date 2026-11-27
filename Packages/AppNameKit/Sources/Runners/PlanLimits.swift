import AppCore
import Foundation

/// The plan's usage limits from a headless `rate_limit_event` (cli-facts, "Plan limits"): how much of the
/// five-hour and the weekly window is used, and when each resets. Account-wide, so the latest one seen in any
/// Session is the current one. Undocumented payload (ADR 0045); unknown shapes give nil.
public struct PlanLimits: Codable, Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        /// 0…1 (the CLI reports two decimals).
        public var utilization: Double
        public var resetsAt: Date

        public init(utilization: Double, resetsAt: Date) {
            self.utilization = utilization
            self.resetsAt = resetsAt
        }
    }

    public var fiveHour: Window?
    public var weekly: Window?
    /// When the event arrived: the values are as of then.
    public var observedAt: Date

    public init(fiveHour: Window?, weekly: Window?, observedAt: Date) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.observedAt = observedAt
    }

    /// From `rate_limit_info` (`unifiedWindows.five_hour` / `seven_day`: `utilization`, `resetsAt` in
    /// epoch seconds).
    public init?(rateLimitInfo info: JSONValue, at now: Date = Date()) {
        func window(_ key: String) -> Window? {
            guard case .number(let u)? = info["unifiedWindows"]?[key]?["utilization"],
                  case .number(let r)? = info["unifiedWindows"]?[key]?["resetsAt"] else { return nil }
            return Window(utilization: u, resetsAt: Date(timeIntervalSince1970: r))
        }
        let five = window("five_hour"), week = window("seven_day")
        guard five != nil || week != nil else { return nil }
        self.init(fiveHour: five, weekly: week, observedAt: now)
    }
}
