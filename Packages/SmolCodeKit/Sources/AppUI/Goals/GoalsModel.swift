import AppCore
import Foundation
import Observation

/// What a Session works towards, turn after turn (ADR 0226). The app's own record: no harness keeps how a goal ended where
/// it can be read without a process.
struct SessionGoal: Codable, Equatable {
    enum State: Codable, Equatable {
        /// It starts when the turn that runs is over.
        case waiting
        case running
        /// Only the user starts it again. `reason`: nil when they paused it.
        case paused(reason: String?, needsUser: Bool)
        case met
    }
    var objective: String
    var state = State.waiting
    /// It ran before: starting it again goes on with the same goal.
    var hasRun = false
    /// Working time in seconds, without what it waited for the user, and how much of it since it was last started.
    var worked: TimeInterval = 0
    var workedThisTime: TimeInterval = 0
    /// Pauses after working this long since it was last started; nil: no limit, unless the user picks one.
    var limit: TimeInterval?
    var turns = 0

    var isOpen: Bool { state == .waiting || state == .running }
}

/// How a goal came to rest, shown where the transcript was then.
struct GoalOutcome: Codable, Equatable {
    /// The transcript file's length at the time.
    var anchor: UInt64
    var text: String
    var worked: TimeInterval
    var turns: Int
    var isMet: Bool
}

@MainActor @Observable
final class GoalsModel {
    struct Record: Codable, Equatable {
        var goal: SessionGoal?
        var outcomes: [GoalOutcome] = []
    }
    static let outcomeLimit = 20
    private static let key = "goals"

    private(set) var records: [String: Record]
    /// When a goal's clock began to run. It stands still while the Mac sleeps.
    private var clocks: [String: SuspendingClock.Instant] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        // Nothing runs before the app does: the app crashed, or was quit before the Runner could say so.
        for (id, r) in records where r.goal?.isOpen == true {
            records[id]?.goal?.state = .paused(reason: Self.closed, needsUser: false)
        }
    }

    static let closed = "\(AppIdentity.name) was closed"

    subscript(_ id: SessionID) -> SessionGoal? {
        get { records[id.rawValue]?.goal }
        set {
            records[id.rawValue, default: Record()].goal = newValue
            save(id)
        }
    }

    func outcomes(of id: SessionID) -> [GoalOutcome] { records[id.rawValue]?.outcomes ?? [] }

    func add(_ outcome: GoalOutcome, to id: SessionID) {
        let all = Array((outcomes(of: id) + [outcome]).suffix(Self.outcomeLimit))
        records[id.rawValue, default: Record()].outcomes = all
        save(id)
    }

    /// The conversation was cut here.
    func forgetOutcomes(of id: SessionID, from offset: UInt64) {
        guard outcomes(of: id).contains(where: { $0.anchor >= offset }) else { return }
        records[id.rawValue]?.outcomes.removeAll { $0.anchor >= offset }
        save(id)
    }

    /// Working time until now.
    func worked(_ id: SessionID) -> TimeInterval { (self[id]?.worked ?? 0) + sinceClock(id) }

    func sinceClock(_ id: SessionID) -> TimeInterval {
        clocks[id.rawValue].map { ($0.duration(to: .now) / .seconds(1)) } ?? 0
    }

    func clockRuns(_ id: SessionID) -> Bool { clocks[id.rawValue] != nil }

    /// Starts the clock, or stops it and adds what it counted.
    func runClock(_ id: SessionID, _ runs: Bool) {
        guard runs != clockRuns(id) else { return }
        if runs {
            clocks[id.rawValue] = .now
        } else {
            let since = sinceClock(id)
            clocks[id.rawValue] = nil
            if var goal = self[id] {
                goal.worked += since
                goal.workedThisTime += since
                self[id] = goal
            }
        }
    }

    private func save(_ id: SessionID) {
        if records[id.rawValue] == Record() { records[id.rawValue] = nil }
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.key)
    }
}

enum GoalText {
    /// In minutes: a goal runs for long, and the pill ticks once a minute.
    static func duration(_ t: TimeInterval) -> String {
        let minutes = Int(t) / 60
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func short(_ t: TimeInterval) -> String { t < 60 ? "< 1 min" : duration(t) }

    static func summary(worked: TimeInterval, turns: Int) -> String {
        duration(worked) + (turns > 0 ? ", \(turns) \(turns == 1 ? "turn" : "turns")" : "")
    }
}
