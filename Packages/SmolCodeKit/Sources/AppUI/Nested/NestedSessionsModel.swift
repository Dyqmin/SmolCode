import AppCore
import Foundation
import Git
import Observation
import ReadModel
import Runners
import SessionIndex

/// The nested Sessions the app knows of (ADR 0205): every card and child with its state, the cards a call waits on, and
/// what the parents' Claude hasn't been told yet. Kept in the index database; the JSONL has none of it.
@MainActor @Observable
final class NestedSessionsModel {
    enum OfferAnswer: Sendable { case newSession, here, nobody }

    private let store: SessionIndexStore
    private(set) var records: [String: NestedSessionRecord] = [:]
    /// `tool_use` ID → record ID: the card's call, and the call that started it.
    private var byToolUse: [String: String] = [:]
    /// Child → parent, for the sidebar.
    private(set) var parents: [String: String] = [:]
    /// Offers whose call is still open. The row draws the offer card only for these.
    private(set) var openOffers: Set<String> = []
    @ObservationIgnored private var waiting: [String: CheckedContinuation<OfferAnswer, Never>] = [:]
    @ObservationIgnored private(set) var notes: [NestedNoteRecord] = []

    /// Children running a turn the app gave them: only its end may wake the parent.
    @ObservationIgnored var briefed: Set<SessionID> = []
    /// Suggestions made in the running turn, by parent.
    @ObservationIgnored var suggestions: [SessionID: Int] = [:]
    /// Turns in a row that only notes started, by parent.
    @ObservationIgnored var noteTurns: [SessionID: Int] = [:]
    @ObservationIgnored var delivering: Set<SessionID> = []
    @ObservationIgnored private var sending: Set<Int64> = []
    @ObservationIgnored var starting: Set<String> = []
    /// Children whose process is starting: not in `parents` yet, but already no parents themselves.
    @ObservationIgnored var startingChildren: Set<SessionID> = []
    /// After this many note turns without a word from the user, notes wait for them.
    static let noteTurnLimit = 5
    static let suggestionLife: TimeInterval = 7 * 24 * 3600

    init(store: SessionIndexStore, now: Date = Date()) {
        self.store = store
        notes = (try? store.nestedNotes()) ?? []
        for var r in (try? store.nestedSessions()) ?? [] {
            let before = r
            switch r.state {
            // Its process ended with the last run of the app, and nothing starts by itself at launch: a card again.
            case .waiting: r.state = .open
            case .open where r.prompt == nil, .accepted: r.state = .expired
            case .open where now.timeIntervalSince(r.createdAt) > Self.suggestionLife: r.state = .expired
            default: break
            }
            if r != before { try? store.save(r) }
            index(r)
        }
    }

    private func index(_ r: NestedSessionRecord) {
        if let old = records[r.id], let child = old.childId, old.state == .started { parents[child] = nil }  // set again below
        records[r.id] = r
        for id in [r.toolUseId, r.startToolUseId].compactMap({ $0 }) { byToolUse[id] = r.id }
        if let child = r.childId, r.state == .started { parents[child] = r.parentId }
    }

    func save(_ r: NestedSessionRecord) {
        guard records[r.id] != r else { return }
        index(r)
        try? store.save(r)
    }

    @discardableResult
    func update(_ id: String, _ change: (inout NestedSessionRecord) -> Void) -> NestedSessionRecord? {
        guard var r = records[id] else { return nil }
        change(&r)
        save(r)
        return r
    }

    func record(toolUse id: String?) -> NestedSessionRecord? { id.flatMap { byToolUse[$0] }.flatMap { records[$0] } }

    func record(child: SessionID) -> NestedSessionRecord? {
        guard parents[child.rawValue] != nil else { return nil }
        return records.values.first { $0.childId == child.rawValue && $0.state == .started }
    }

    func children(of parent: SessionID) -> [NestedSessionRecord] {
        records.values.filter { $0.parentId == parent.rawValue && $0.state == .started }.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: Offers

    /// The offer a Session's call waits on.
    func openOffer(of parent: SessionID) -> NestedSessionRecord? {
        guard !openOffers.isEmpty else { return nil }
        return openOffers.compactMap { records[$0] }.first { $0.parentId == parent.rawValue }
    }

    /// The Sessions with a call that waits on an offer.
    var parentsWithOffer: Set<SessionID> { Set(openOffers.compactMap { records[$0].map { SessionID($0.parentId) } }) }

    /// Waits for the card's answer; `nobody` when the call is cancelled (the turn was stopped, the process ended).
    func answer(to id: String) async -> OfferAnswer {
        openOffers.insert(id)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { openOffers.remove(id); c.resume(returning: .nobody) } else { waiting[id] = c }
            }
        } onCancel: {
            Task { @MainActor in self.resolve(id, .nobody) }
        }
    }

    func resolve(_ id: String, _ answer: OfferAnswer) {
        openOffers.remove(id)
        waiting.removeValue(forKey: id)?.resume(returning: answer)
    }

    // MARK: Notes

    @discardableResult
    func add(_ note: NestedNoteRecord) -> NestedNoteRecord? {
        guard let saved = try? store.add(note) else { return nil }
        notes.append(saved)
        return saved
    }

    /// Those nobody is sending yet.
    func notes(for parent: SessionID) -> [NestedNoteRecord] { notes.filter { $0.parentId == parent.rawValue && $0.id.map(sending.contains) != true } }

    /// A message takes these along: until it went out (`remove`) or didn't (`giveBack`), no other one does.
    func take(_ notes: [NestedNoteRecord]) { sending.formUnion(notes.compactMap(\.id)) }
    func giveBack(_ notes: [NestedNoteRecord]) { sending.subtract(notes.compactMap(\.id)) }

    func remove(_ delivered: [NestedNoteRecord]) {
        let ids = delivered.compactMap(\.id)
        guard !ids.isEmpty else { return }
        try? store.removeNestedNotes(ids)
        notes.removeAll { $0.id.map(ids.contains) == true }
        sending.subtract(ids)
    }
}

/// What an offer does (ADR 0205): the card's "Don't ask again" and Settings change it.
enum NestedOfferPolicy: String, CaseIterable, Identifiable {
    case ask, newSession, here

    static let key = "nestedOfferPolicy"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: "Ask each time"
        case .newSession: "Always start a new Session"
        case .here: "Always do it here"
        }
    }
}

/// What a card's Options change.
struct NestedOptions: Equatable {
    var worktree: Bool
    var model: String?
    var effort: String?
    var mode: SessionMode?
}

/// A child's approval or question, shown in its parent.
struct NestedRequest {
    let child: SessionID
    let title: String
    let runtime: SessionRuntime
    let waiting: SessionRuntime.Waiting
}

/// A child as its row in the parent shows it.
struct NestedStatus: Equatable {
    var state: AttentionState
    var line: String
    var needsInput = false
}
