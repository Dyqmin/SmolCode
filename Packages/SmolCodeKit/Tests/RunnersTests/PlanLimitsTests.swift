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
        #expect(limits.fiveHour?.utilization == 0)
        #expect(limits.weekly?.utilization == 0.16)  // not the Fable line, not the tips' percentages
        // 2am Warsaw (UTC+1 in November) = 01:00 UTC.
        #expect(limits.fiveHour?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-28T01:00:00Z"))
        #expect(limits.weekly?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-29T23:00:00Z"))
    }

    @Test func resetTextVariants() {
        let now = ISO8601DateFormatter().date(from: "2026-12-30T12:00:00Z")!
        let utc = TimeZone(identifier: "UTC")
        #expect(PlanLimits.resetDate("Dec 30 at 2:30pm", timeZone: utc, now: now) == ISO8601DateFormatter().date(from: "2026-12-30T14:30:00Z"))
        // Across New Year: Jan 2 is next year's.
        #expect(PlanLimits.resetDate("Jan 2 at 12am", timeZone: utc, now: now) == ISO8601DateFormatter().date(from: "2027-01-02T00:00:00Z"))
        #expect(PlanLimits.resetDate("soon", timeZone: utc, now: now) == nil)
        // An unreadable reset keeps the percentage.
        #expect(PlanLimits.window("Current session: 42% used · resets whenever", now: now)?.utilization == 0.42)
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
        #expect(PlanLimits(usageText: text)?.fiveHour?.utilization == 0.07)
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
        #expect(limits.fiveHour != nil && limits.weekly != nil)
        print("LIMITS", limits)
    }
}
