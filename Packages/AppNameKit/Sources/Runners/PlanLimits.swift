import AppCore
import Foundation

/// The plan's usage limits from a headless `rate_limit_event` (cli-facts, "Plan limits"): how much of the
/// five-hour and the weekly window is used, and when each resets. Account-wide, so the latest one seen in any
/// Session is the current one. Undocumented payload (ADR 0045); unknown shapes give nil.
public struct PlanLimits: Codable, Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        /// 0…1 (the CLI reports two decimals).
        public var utilization: Double
        /// Nil when `/usage`'s reset text couldn't be read.
        public var resetsAt: Date?

        public init(utilization: Double, resetsAt: Date?) {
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

    /// From `/usage`'s text (cli-facts, "Plan limits"): "Current session: 0% used · resets Nov 28 at 2am
    /// (Europe/Warsaw)" is the five-hour window, "Current week (all models): …" the weekly one. Other lines
    /// (per-model weeks, tips) are ignored.
    public init?(usageText text: String, at now: Date = Date()) {
        var five: Window?, week: Window?
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("Current session:") { five = Self.window(line, now: now) }
            else if line.hasPrefix("Current week (all models):") { week = Self.window(line, now: now) }
        }
        guard five != nil || week != nil else { return nil }
        self.init(fiveHour: five, weekly: week, observedAt: now)
    }

    /// "…: 16% used · resets Nov 30 at 12am (Europe/Warsaw)".
    static func window(_ line: String, now: Date) -> Window? {
        guard let match = line.firstMatch(of: /:\s*(\d+(?:\.\d+)?)%\s*used/), let percent = Double(match.1) else { return nil }
        var resets: Date?
        if let r = line.firstMatch(of: /resets\s+(.+?)\s*\(([^)]+)\)\s*$/) {
            resets = resetDate(String(r.1), timeZone: TimeZone(identifier: String(r.2)), now: now)
        }
        return Window(utilization: percent / 100, resetsAt: resets)
    }

    /// "Nov 28 at 2am", "Nov 28 at 2:30pm", "Nov 28" in the given zone; the year is the one that puts it
    /// closest after `now` (a reset is never long past).
    static func resetDate(_ text: String, timeZone: TimeZone?, now: Date) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone ?? .current
        let posix = Locale(identifier: "en_US_POSIX")
        let cleaned = text.replacingOccurrences(of: " at ", with: " ")
        for format in ["MMM d h:mma", "MMM d ha", "MMM d"] {
            let f = DateFormatter()
            f.locale = posix
            f.timeZone = cal.timeZone
            f.dateFormat = format
            f.amSymbol = "am"
            f.pmSymbol = "pm"
            guard let parsed = f.date(from: cleaned) else { continue }
            var parts = cal.dateComponents([.month, .day, .hour, .minute], from: parsed)
            let year = cal.component(.year, from: now)
            for y in [year, year + 1] {
                parts.year = y
                if let d = cal.date(from: parts), d > now.addingTimeInterval(-86_400) { return d }
            }
        }
        return nil
    }
}
