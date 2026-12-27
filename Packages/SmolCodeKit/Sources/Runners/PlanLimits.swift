import AppCore
import Foundation

/// A plan's usage limits as last read: how much of each window is used, and when it resets. They count for the whole login, so the
/// latest reading from any of its Sessions is the current one. Undocumented payloads (ADR 0045); unknown shapes give nil.
public struct PlanLimits: Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        /// In seconds: what tells one window from another.
        public var length: TimeInterval
        /// 0…1.
        public var utilization: Double
        /// Nil when it isn't known.
        public var resetsAt: Date?

        public init(length: TimeInterval, utilization: Double, resetsAt: Date?) {
            (self.length, self.utilization, self.resetsAt) = (length, utilization, resetsAt)
        }

        public static let fiveHours: TimeInterval = 5 * 3600
        public static let week: TimeInterval = 7 * 86400
    }

    /// Shortest first.
    public var windows: [Window]
    /// When they came: the values are as of then.
    public var observedAt: Date
    /// The harness's own ID of the login they belong to, where it says so. Another one replaces the reading.
    public var owner: String?
    /// What's missing is unchanged, not gone.
    public var isPartial = false

    public init(windows: [Window], observedAt: Date, owner: String? = nil, isPartial: Bool = false) {
        self.windows = windows.sorted { $0.length < $1.length }
        (self.observedAt, self.owner, self.isPartial) = (observedAt, owner, isPartial)
    }

    public func window(_ length: TimeInterval) -> Window? { windows.first { $0.length == length } }

    /// This reading after `last`: the newest wins, and a partial one keeps what it doesn't say.
    public func following(_ last: PlanLimits?) -> PlanLimits {
        guard let last else { return self }
        guard observedAt >= last.observedAt else { return last }
        guard isPartial, owner == nil || last.owner == nil || owner == last.owner else { return self }
        let kept = last.windows.filter { window($0.length) == nil }
        return PlanLimits(windows: windows + kept, observedAt: observedAt, owner: owner ?? last.owner)
    }

    /// The five-hour and the weekly window of Claude Code's readings.
    private init?(five: (Double, Date?)?, week: (Double, Date?)?, at now: Date) {
        guard five != nil || week != nil else { return nil }
        self.init(windows: [five.map { Window(length: Window.fiveHours, utilization: $0.0, resetsAt: $0.1) },
                            week.map { Window(length: Window.week, utilization: $0.0, resetsAt: $0.1) }].compactMap { $0 }, observedAt: now)
    }

    /// From Codex's `rateLimits` (codex-facts, "Plan limits"): percent, and a length in minutes. An update may leave windows out, or have
    /// none at all, which says nothing. A limit of one model only isn't the plan's.
    public init?(codex limits: JSONValue, owner: String? = nil, isPartial: Bool, at now: Date = Date()) {
        guard [nil, "codex"].contains(limits["limitId"]?.stringValue) else { return nil }
        let windows = ["primary", "secondary"].compactMap { key -> Window? in
            guard let w = limits[key], let percent = w["usedPercent"]?.doubleValue, let minutes = w["windowDurationMins"]?.doubleValue else { return nil }
            return Window(length: minutes * 60, utilization: percent / 100, resetsAt: w["resetsAt"]?.doubleValue.map(Date.init(timeIntervalSince1970:)))
        }
        guard !windows.isEmpty else { return nil }
        self.init(windows: windows, observedAt: now, owner: owner, isPartial: isPartial)
    }

    /// What asks Codex for them: free, and needs no thread.
    public static let codexRequest: (method: String, params: [String: JSONValue]) = ("account/rateLimits/read", ["excludeResetCreditDetails": true])

    /// From the answer to `codexRequest`.
    public init?(codexRead answer: JSONValue, at now: Date = Date()) {
        self.init(codex: answer["rateLimits"] ?? .null, owner: answer["accountId"]?.stringValue, isPartial: false, at: now)
    }

    /// From `rate_limit_info` (`unifiedWindows.five_hour` / `seven_day`: `utilization`, `resetsAt` in
    /// epoch seconds).
    public init?(rateLimitInfo info: JSONValue, at now: Date = Date()) {
        func window(_ key: String) -> (Double, Date?)? {
            guard case .number(let u)? = info["unifiedWindows"]?[key]?["utilization"],
                  case .number(let r)? = info["unifiedWindows"]?[key]?["resetsAt"] else { return nil }
            return (u, Date(timeIntervalSince1970: r))
        }
        self.init(five: window("five_hour"), week: window("seven_day"), at: now)
    }

    /// From `/usage`'s text (cli-facts, "Plan limits"): "Current session: 0% used · resets Nov 28 at 2am
    /// (Europe/Warsaw)" is the five-hour window, "Current week (all models): …" the weekly one. Other lines
    /// (per-model weeks, tips) are ignored.
    public init?(usageText text: String, at now: Date = Date()) {
        var five: (Double, Date?)?, week: (Double, Date?)?
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("Current session:") { five = Self.window(line, now: now) }
            else if line.hasPrefix("Current week (all models):") { week = Self.window(line, now: now) }
        }
        self.init(five: five, week: week, at: now)
    }

    /// "…: 16% used · resets Nov 30 at 12am (Europe/Warsaw)".
    static func window(_ line: String, now: Date) -> (Double, Date?)? {
        guard let match = line.firstMatch(of: /:\s*(\d+(?:\.\d+)?)%\s*used/), let percent = Double(match.1) else { return nil }
        var resets: Date?
        if let r = line.firstMatch(of: /resets\s+(.+?)\s*\(([^)]+)\)\s*$/) {
            resets = resetDate(String(r.1), timeZone: TimeZone(identifier: String(r.2)), now: now)
        }
        return (percent / 100, resets)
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

extension PlanLimits: Codable {
    private enum Key: String, CodingKey { case windows, observedAt, owner, fiveHour, weekly }
    /// Before windows had a length there were two of them, by name.
    private struct Old: Codable { var utilization: Double; var resetsAt: Date? }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        var windows = try c.decodeIfPresent([Window].self, forKey: .windows) ?? []
        for (key, length) in [(Key.fiveHour, Window.fiveHours), (.weekly, Window.week)] {
            if let old = try c.decodeIfPresent(Old.self, forKey: key) { windows.append(Window(length: length, utilization: old.utilization, resetsAt: old.resetsAt)) }
        }
        self.init(windows: windows, observedAt: try c.decode(Date.self, forKey: .observedAt), owner: try c.decodeIfPresent(String.self, forKey: .owner))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(windows, forKey: .windows)
        try c.encode(observedAt, forKey: .observedAt)
        try c.encodeIfPresent(owner, forKey: .owner)
    }
}
