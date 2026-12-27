import AppCore
import Foundation
import Observation
import Runners

/// What's known about use: each login's plan limits (ADRs 0052, 0227), the models' context windows, and the open `/context` or
/// `/usage` report. It knows logins and Sessions by their IDs only; which one is shown is the caller's to say.
@MainActor @Observable
final class UsageStore {
    /// Each login's latest limits, kept across launches.
    private(set) var limits: [AccountKey: PlanLimits]
    /// A reading the user asked for is on its way (the status strip's limit rows show "…").
    private(set) var isRefreshing = false
    /// Context windows learned from headless results, by model id (cli-facts: the JSONL lacks them).
    private(set) var contextWindows: [String: Int]
    /// A native view for a built-in (`/context`, `/usage`), shown as a sheet.
    var report: NativeReport?

    @ObservationIgnored private var saved: [AccountKey: PlanLimits]
    /// Sessions whose `/usage` waits for its reply, with the login it was asked for: by the time it comes, another Session may be selected.
    @ObservationIgnored private var asked: [SessionID: AccountKey] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = Self.storedLimits(in: defaults)
        limits = stored
        saved = stored
        contextWindows = (defaults.dictionary(forKey: "contextWindows") as? [String: Int]) ?? [:]
    }

    // MARK: Context windows

    func learn(contextWindows windows: [String: Int]) {
        let new = contextWindows.merging(windows.filter { $0.value > 0 }) { $1 }
        guard new != contextWindows else { return }
        contextWindows = new
        defaults.set(new, forKey: "contextWindows")
    }

    // MARK: Plan limits

    /// The latest reading of a login's limits (ADR 0052, 0109), from any of its Sessions' turns, a `/usage` the user typed, or a refresh.
    func learn(_ reading: PlanLimits, of key: AccountKey) {
        let last = limits[key], new = reading.following(last)
        guard new != last else { return }
        limits[key] = new
        // They can come with every model call; between these, only their age changes.
        let saved = saved[key]
        guard saved?.windows != new.windows || saved?.owner != new.owner || new.observedAt.timeIntervalSince(saved?.observedAt ?? .distantPast) > 60 else { return }
        save()
    }

    /// Another login, or one without a plan.
    func forget(_ key: AccountKey) {
        guard limits.removeValue(forKey: key) != nil else { return }
        save()
    }

    /// Takes one reading at a time; another refresh meanwhile does nothing.
    func refresh(_ key: AccountKey, reading: () async throws -> PlanLimits) async throws {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        learn(try await reading(), of: key)
    }

    private func save() {
        saved = limits
        let stored = Dictionary(uniqueKeysWithValues: limits.compactMap { key, value in (try? JSONEncoder().encode(value)).map { (key.text, $0) } })
        defaults.set(stored, forKey: "planLimitsByAccount")
    }

    /// Before there were two harnesses the keys were Claude Code's Account IDs, and before Accounts there was one value.
    private static func storedLimits(in d: UserDefaults) -> [AccountKey: PlanLimits] {
        var result: [AccountKey: PlanLimits] = [:]
        for (text, value) in d.dictionary(forKey: "planLimitsByAccount") ?? [:] {
            let old = Int64(text).map { AccountKey(Harness.accountsBeforeCodex, account: $0 == 1 ? nil : $0) }
            guard let key = AccountKey(text: text) ?? old, let data = value as? Data,
                  let limits = try? JSONDecoder().decode(PlanLimits.self, from: data) else { continue }
            result[key] = limits
        }
        if result.isEmpty, let old = d.data(forKey: "planLimits").flatMap({ try? JSONDecoder().decode(PlanLimits.self, from: $0) }) {
            result[AccountKey(Harness.accountsBeforeCodex)] = old
        }
        return result
    }

    // MARK: `/usage`

    /// `/usage` goes to the Session, which runs under `key`.
    func ask(_ id: SessionID, of key: AccountKey) { asked[id] = key }

    /// No reply will come: it wasn't sent, or the process ended.
    func stopWaiting(for id: SessionID) { asked[id] = nil }

    /// A reply no model wrote. Not a `/usage` one unless this Session was asked.
    func received(localReply text: String, from id: SessionID) {
        guard let key = asked.removeValue(forKey: id) else { return }
        if let reading = PlanLimits(usageText: text) { learn(reading, of: key) }
        report = .usage(text)
    }
}
