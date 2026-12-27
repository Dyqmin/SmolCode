import AppCore
import Darwin
import Foundation
import Processes
import Testing
@testable import Runners

struct PlanLimitsTests {
    /// The payload as `claude -p` 2.1.332 sent it (cli-facts, "Plan limits").
    @Test func readsBothWindowsFromARateLimitEvent() throws {
        let line = #"{"status":"allowed","resetsAt":1795807800,"rateLimitType":"five_hour","overageStatus":"allowed","overageResetsAt":1796083200,"isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":1795807800,"status":"allowed"},"seven_day":{"utilization":0.15,"resetsAt":1795993200,"status":"allowed"}}}"#
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        let limits = try #require(PlanLimits(rateLimitInfo: info, at: Date(timeIntervalSince1970: 1)))
        #expect(limits.window(PlanLimits.Window.fiveHours) == .init(length: PlanLimits.Window.fiveHours, utilization: 0.1, resetsAt: Date(timeIntervalSince1970: 1795807800)))
        #expect(limits.window(PlanLimits.Window.week)?.utilization == 0.15)
        #expect(limits.observedAt == Date(timeIntervalSince1970: 1))
    }

    @Test func unknownShapesGiveNothing() throws {
        let info = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"status":"allowed"}"#.utf8))
        #expect(PlanLimits(rateLimitInfo: info) == nil)
        #expect(PlanLimits(rateLimitInfo: .null) == nil)
    }
}

/// Codex's limits (codex-facts, "Plan limits").
struct CodexPlanLimitsTests {
    private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    private let start = Date(timeIntervalSince1970: 1_798_340_000)
    /// `account/rateLimits/read` of codex-cli 0.180.0, trimmed, with another account ID.
    private static let read = #"{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","limitName":null,"primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":1798344469},"secondary":{"usedPercent":6,"windowDurationMins":10080,"resetsAt":1798886272},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"planType":"plus"},"accountId":"acc-1"}"#

    @Test func aReadHasBothWindowsAndItsOwner() throws {
        let limits = try #require(PlanLimits(codexRead: json(Self.read), at: start))
        #expect(limits.windows == [.init(length: 18000, utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_798_344_469)),
                                   .init(length: 604_800, utilization: 0.06, resetsAt: Date(timeIntervalSince1970: 1_798_886_272))])
        #expect(limits.owner == "acc-1" && !limits.isPartial)
    }

    @Test func anUpdateKeepsWhatItLeavesOut() throws {
        let last = try #require(PlanLimits(codexRead: json(Self.read), at: start))
        let update = try #require(PlanLimits(codex: json(#"{"limitId":"codex","primary":{"usedPercent":9,"windowDurationMins":300,"resetsAt":1798344470},"secondary":null}"#),
                                             isPartial: true, at: start + 60))
        let new = update.following(last)
        #expect(new.windows.map(\.utilization) == [0.09, 0.06] && new.owner == "acc-1" && new.observedAt == start + 60 && !new.isPartial)
        #expect(last.following(new) == new)  // an older one that comes late
    }

    /// Without a plan every window is null; another model's limit is a quota of its own.
    @Test func updatesThatSayNothingAboutThePlanAreIgnored() throws {
        for text in [#"{"limitId":"codex","primary":null,"secondary":null}"#, "{}",
                     #"{"limitId":"codex_other","limitName":"Other","primary":{"usedPercent":12,"windowDurationMins":300}}"#] {
            #expect(try PlanLimits(codex: json(text), isPartial: true) == nil, "\(text)")
        }
    }

    @Test func anotherLoginReplacesTheReading() throws {
        let last = try #require(PlanLimits(codexRead: json(Self.read), at: start))
        let other = PlanLimits(windows: [.init(length: 18000, utilization: 0.5, resetsAt: nil)], observedAt: start + 1, owner: "acc-2", isPartial: true)
        #expect(other.following(last).windows.count == 1)
    }

    @Test func storedReadingsOfOlderVersionsStillOpen() throws {
        let old = #"{"fiveHour":{"utilization":0.1,"resetsAt":10},"weekly":{"utilization":0.2},"observedAt":5}"#
        let limits = try JSONDecoder().decode(PlanLimits.self, from: Data(old.utf8))
        #expect(limits.windows.map(\.length) == [18000, 604_800] && limits.windows.map(\.utilization) == [0.1, 0.2])
        #expect(try JSONDecoder().decode(PlanLimits.self, from: JSONEncoder().encode(limits)) == limits)
    }
}

struct UsageTextTests {
    /// `/usage` as `claude -p` 2.1.332 answered it (cli-facts, "Plan limits"), tips trimmed.
    static let text = """
        You are currently using your subscription to power your Claude Code usage

        Current session: 0% used · resets Nov 28 at 2am (Europe/Warsaw)
        Current week (all models): 16% used · resets Nov 30 at 12am (Europe/Warsaw)
        Current week (Fable): 0% used · resets Nov 30 at 12am (Europe/Warsaw)

        What's contributing to your usage?
          87%  Review sessions active over many hours · whole sessions with requests in 8 or more separate hours
        """

    @Test func readsTheSessionAndWeekLines() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-27T19:00:00Z")!
        let limits = try #require(PlanLimits(usageText: Self.text, at: now))
        #expect(limits.window(PlanLimits.Window.fiveHours)?.utilization == 0)
        #expect(limits.window(PlanLimits.Window.week)?.utilization == 0.16)  // not the Fable line, not the tips' percentages
        // 2am Warsaw (UTC+1 in November) = 01:00 UTC.
        #expect(limits.window(PlanLimits.Window.fiveHours)?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-28T01:00:00Z"))
        #expect(limits.window(PlanLimits.Window.week)?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-29T23:00:00Z"))
    }

    @Test func resetTextVariants() {
        let now = ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z")!
        let utc = TimeZone(identifier: "UTC")
        #expect(PlanLimits.resetDate("Dec 30 at 2:30pm", timeZone: utc, now: now) == ISO8601DateFormatter().date(from: "2026-12-30T14:30:00Z"))
        // Across New Year: Jan 2 is next year's.
        #expect(PlanLimits.resetDate("Jan 2 at 12am", timeZone: utc, now: now) == ISO8601DateFormatter().date(from: "2027-01-02T00:00:00Z"))
        #expect(PlanLimits.resetDate("soon", timeZone: utc, now: now) == nil)
        // An unreadable reset keeps the percentage.
        #expect(PlanLimits.window("Current session: 42% used · resets whenever", now: now)?.0 == 0.42)
        #expect(PlanLimits(usageText: "nothing here") == nil)
    }
}

struct UsageCheckTests {
    private func supervisor(_ dir: URL) -> ProcessSupervisor {
        ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")), gracePeriod: .seconds(1), log: { _ in })
    }

    /// A fake `claude` that answers like `-p /usage`: init, the synthetic message, a free result.
    @Test func returnsTheSyntheticAnswer() async throws {
        let dir = try makeTempDir()
        let exe = dir.appending(path: "claude")
        try """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(dir.path)/args.txt"
            echo '{"type":"system","subtype":"init"}'
            echo '{"type":"assistant","message":{"model":"<synthetic>","content":[{"type":"text","text":"Current session: 7% used · resets Nov 28 at 2am (UTC)"}]}}'
            echo '{"type":"result","total_cost_usd":0}'
            """.write(to: exe, atomically: true, encoding: .utf8)
        chmod(exe.path, 0o755)
        let text = try await UsageCheck.run(supervisor: supervisor(dir), executable: exe, cwd: dir.appending(path: "UsageCheck"))
        #expect(PlanLimits(usageText: text)?.window(PlanLimits.Window.fiveHours)?.utilization == 0.07)
        let args = try String(contentsOf: dir.appending(path: "args.txt"), encoding: .utf8)
        #expect(args.contains("--no-session-persistence") && args.contains("/usage"))
    }

    @Test func noAnswerIsAnError() async throws {
        let dir = try makeTempDir()
        let exe = dir.appending(path: "claude")
        try "#!/bin/sh\necho oops >&2\nexit 1\n".write(to: exe, atomically: true, encoding: .utf8)
        chmod(exe.path, 0o755)
        await #expect(throws: UsageCheck.Failure.self) {
            try await UsageCheck.run(supervisor: supervisor(dir), executable: exe, cwd: dir)
        }
    }

    /// The real CLI, only on request (`SMOLCODE_REAL_CLI=/path/to/claude`): costs nothing, but spawns it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"] != nil))
    func realCLIAnswersWithLimits() async throws {
        let dir = try makeTempDir()
        let exe = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"]!)
        let text = try await UsageCheck.run(supervisor: supervisor(dir), executable: exe, cwd: dir.appending(path: "UsageCheck"))
        print("USAGE-CWD", dir.appending(path: "UsageCheck").path)
        let limits = try #require(PlanLimits(usageText: text))
        #expect(limits.window(PlanLimits.Window.fiveHours) != nil && limits.window(PlanLimits.Window.week) != nil)
        print("LIMITS", limits)
    }
}
