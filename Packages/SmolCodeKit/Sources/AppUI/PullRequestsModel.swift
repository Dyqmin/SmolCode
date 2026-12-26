import AppCore
import AppKit
import Foundation
import Git
import GRDB
import ReadModel
import SessionIndex

/// The Sessions' pull requests and what GitHub last said about them (ADR 0177). The index holds which PRs a Session
/// has (its own `pr-link` lines, PRs found by the branches it was on) and GitHub's answers; this reads them for the
/// sidebar's badge and the transcript's link titles, and asks GitHub on events only: the app becoming active, a
/// turn ending, a PR showing up. No timer: a quiet app asks nothing.
@MainActor @Observable
final class PullRequestsModel {
    struct Item: Equatable, Identifiable, Sendable {
        var url: String
        var repository: String
        var number: Int
        /// `link` (Claude opened or named it in the Session) or `branch` (its head is a branch the Session was on).
        var source: String
        var status: PullRequestStatus?
        var id: String { url }
        var host: String { URL(string: url)?.host() ?? "" }
    }

    /// Each Session's PRs, in the order it came to them.
    private(set) var bySession: [String: [Item]] = [:]
    /// Why GitHub couldn't be asked, by host (the hover card says so).
    private(set) var problems: [String: GitHubProblem] = [:]
    /// Moves when a title or state the transcript shows changed: its replies with PR links are built again.
    private(set) var titlesVersion = 0

    /// On activation, a refresh only when the last one is older than this.
    static let activationInterval: TimeInterval = 3 * 60
    /// A refresh skips an open PR's status younger than this, and a branch looked up more recently than that.
    static let statusMaxAge: TimeInterval = 2 * 60
    static let branchInterval: TimeInterval = 30 * 60
    /// Sessions whose branches are looked up on a refresh: active in this window.
    static let recentSessions: TimeInterval = 14 * 24 * 3600

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private var client: GitHubClient?
    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var queued: Request?
    /// Callers waiting for the queue to drain (`refreshNow`).
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    /// PRs asked about this run: a PR that shows up is asked once by itself.
    @ObservationIgnored private var asked: Set<String> = []
    /// PRs GitHub says don't exist, or nobody signed in sees.
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private var lookedUp: [BranchQuery: Date] = [:]
    @ObservationIgnored private var defaultBranches: [ForgeRepository: String] = [:]
    @ObservationIgnored private var newLinks: Task<Void, Never>?

    /// The shell's `PATH` once something read it (`gh` may live on it), else nil.
    @ObservationIgnored var shellPATH: @MainActor () -> String? = { nil }

    /// `client` is for tests; the app asks GitHub with `gh`'s tokens, from the first ask on.
    init(store: SessionIndexStore, client: GitHubClient? = nil) {
        self.store = store
        self.client = client
    }

    private func makeClient() -> GitHubClient {
        let path = shellPATH() ?? ProcessInfo.processInfo.environment["PATH"]
        return GitHubClient(tokens: GhAuth(executable: GhAuth.locate(path: path)), userAgent: AppIdentity.name)
    }

    /// Follows the index. Spawns nothing by itself; a PR without an answer yet is asked about once.
    func start() {
        let observation = ValueObservation.tracking { db in try SessionIndexStore.sessionPullRequests(db) }.removeDuplicates()
        self.observation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] rows in
            MainActor.assumeIsolated { self?.apply(rows) }
        }
    }

    private func apply(_ rows: [SessionPullRequest]) {
        let decoder = Self.decoder
        var next: [String: [Item]] = [:]
        for row in rows {
            let status = row.status.flatMap { try? decoder.decode(PullRequestStatus.self, from: Data($0.utf8)) }
            next[row.sessionId, default: []].append(Item(url: row.url, repository: row.repository, number: row.number,
                                                         source: row.source, status: status))
        }
        if next != bySession { bySession = next }
        // Links in replies read "repo#N · title" (ADR 0153).
        let directory = PullRequestDirectory.shared
        let before = directory.version
        defer { if directory.version != before { titlesVersion += 1 } }
        for item in next.values.joined() {
            let ref = PullRequestRef(repository: item.repository, number: item.number, url: item.url)
            directory.note([ref])
            if let s = item.status { directory.update(ref, title: s.title, state: Self.stateName(s)) }
        }
        let unasked = Set(next.values.joined().filter { $0.status == nil }.map(\.url)).subtracting(asked).subtracting(missing)
            .filter { PullRequestID(url: $0) != nil }
        guard !unasked.isEmpty else { return }
        // A `pr-link` is often written twice in a row: one ask for both.
        newLinks?.cancel()
        newLinks = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.request(Request(urls: unasked))
        }
    }

    static func stateName(_ s: PullRequestStatus) -> String {
        s.state == .open && s.isDraft ? "draft" : s.state.rawValue
    }

    // MARK: Events

    /// The app became active: everything recent, unless that was done a few minutes ago.
    func appBecameActive() {
        if let last = lastRefresh, Date().timeIntervalSince(last) < Self.activationInterval { return }
        request(Request(all: true))
    }

    /// A Session's turn ended: it may have opened, pushed to or merged a PR.
    func turnEnded(_ id: SessionID) {
        request(Request(sessions: [id.rawValue]))
    }

    /// A Session's PRs, asked about now (the `get_status` App tool, ADR 0178). Returns when the answer is stored.
    func refreshNow(_ id: SessionID) async {
        let r = Request(sessions: [id.rawValue])
        if running {
            if queued == nil { queued = r } else { queued!.merge(r) }
            await withCheckedContinuation { waiters.append($0) }
        } else {
            await perform(r)
        }
    }

    struct Request {
        var all = false
        var sessions: Set<String> = []
        var urls: Set<String> = []

        mutating func merge(_ other: Request) {
            all = all || other.all
            sessions.formUnion(other.sessions)
            urls.formUnion(other.urls)
        }
    }

    private func request(_ r: Request) {
        Task { await perform(r) }
    }

    /// Runs one refresh at a time; requests made meanwhile are merged into the next one.
    private func perform(_ first: Request) async {
        guard !running else {
            if queued == nil { queued = first } else { queued!.merge(first) }
            return
        }
        running = true
        var next: Request? = first
        while let r = next {
            await run(r)
            next = queued
            queued = nil
        }
        running = false
        let done = waiters
        waiters = []
        for w in done { w.resume() }
    }

    // MARK: Asking

    private func run(_ r: Request) async {
        let now = Date()
        if r.all { lastRefresh = now }
        // A named Session's PR may have been indexed a moment ago, before the observation told.
        if !r.sessions.isEmpty, let rows = try? await store.db.read({ try SessionIndexStore.sessionPullRequests($0) }) { apply(rows) }
        let cached = (try? store.cachedPullRequestStates()) ?? [:]

        // Statuses: open or never answered; on a full refresh, not those answered in the last minutes.
        var ids = Set<PullRequestID>()
        for (session, items) in bySession where r.all || r.sessions.contains(session) {
            let forced = r.sessions.contains(session)
            for item in items where !missing.contains(item.url) {
                guard let id = PullRequestID(url: item.url) else { continue }
                if let c = cached[item.url] {
                    if c.state != "open" { continue }
                    if !forced, now.timeIntervalSince(c.fetchedAt) < Self.statusMaxAge { continue }
                }
                ids.insert(id)
            }
        }
        for url in r.urls where cached[url] == nil { if let id = PullRequestID(url: url) { ids.insert(id) } }

        // Branches: recent Sessions' (or the named ones'), in their `origin` and the repositories of their PRs.
        let sessions: [BranchSession]
        if r.all {
            sessions = (try? store.branchSessions(activeSince: now.addingTimeInterval(-Self.recentSessions))) ?? []
        } else if !r.sessions.isEmpty {
            sessions = (try? store.branchSessions(ids: Array(r.sessions))) ?? []
        } else {
            sessions = []
        }
        var queries: [BranchQuery: [BranchSession]] = [:]
        var origins: [String: ForgeRepository] = [:]
        for s in sessions {
            let origin = s.cwd.flatMap { GitRepo.find(containing: URL(fileURLWithPath: $0))?.remoteURL() }
                .flatMap(ForgeRepository.init(remoteURL:))
            if let origin { origins[s.id] = origin }
            var repos = origin.map { [$0] } ?? []
            for item in bySession[s.id] ?? [] where item.source == "link" {
                let repo = ForgeRepository(host: item.host, repository: item.repository)
                if !repos.contains(repo) { repos.append(repo) }
            }
            for repo in repos {
                for branch in s.branches where defaultBranches[repo] != branch {
                    let q = BranchQuery(repository: repo, branch: branch)
                    if !r.sessions.contains(s.id), let t = lookedUp[q], now.timeIntervalSince(t) < Self.branchInterval { continue }
                    queries[q, default: []].append(s)
                }
            }
        }
        guard !ids.isEmpty || !queries.isEmpty else { return }
        asked.formUnion(ids.map(\.url))

        let client = client ?? makeClient()
        self.client = client
        async let statusAnswer = client.statuses(Array(ids))
        async let branchAnswer = client.pullRequests(on: Array(queries.keys))
        let (statuses, branches) = await (statusAnswer, branchAnswer)

        var rows: [PullRequestCacheRecord] = []
        for status in statuses.found.values { if let row = Self.record(status, at: now) { rows.append(row) } }
        missing.formUnion(statuses.missing.map(\.url))
        var bindings: [SessionPullRequestRecord] = []
        for (q, prs) in branches.found {
            lookedUp[q] = now
            for pr in prs {
                if let row = Self.record(pr, at: now) { rows.append(row) }
                for s in queries[q] ?? [] where Self.belongs(pr, to: s, lookedUpIn: q.repository, origin: origins[s.id]) {
                    bindings.append(SessionPullRequestRecord(sessionId: s.id, url: pr.id.url, repository: pr.id.repository,
                                                             number: pr.id.number, source: "branch", seenAt: now))
                }
            }
        }
        defaultBranches.merge(branches.defaultBranches) { $1 }
        var hosts = Set(ids.map(\.host)).union(queries.keys.map(\.repository.host))
        for problem in [statuses.problem, branches.problem].compactMap({ $0 }) {
            let host: String? = if case .notSignedIn(let h) = problem { h } else { nil }
            for h in host.map({ [$0] }) ?? Array(hosts) { problems[h] = problem; hosts.remove(h) }
        }
        for h in hosts where problems[h] != nil { problems[h] = nil }
        do {
            try store.savePullRequests(rows)
            try store.bindBranchPullRequests(bindings)
            // Read back at once: the observation delivers later, and `refreshNow`'s caller answers from `bySession`.
            apply(try await store.db.read { try SessionIndexStore.sessionPullRequests($0) })
        } catch {
            problems["index"] = .failed(String(describing: error))
        }
    }

    static func record(_ status: PullRequestStatus, at date: Date) -> PullRequestCacheRecord? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        guard let json = try? encoder.encode(status) else { return nil }
        return PullRequestCacheRecord(url: status.id.url, state: status.state.rawValue, fetchedAt: date,
                                      json: String(decoding: json, as: UTF8.self))
    }

    /// A PR found by a branch belongs to the Session when its head is that repository's branch (or the Session's
    /// `origin`'s, for a PR from a fork) and it wasn't closed before the Session began: a branch name used again
    /// later doesn't bring the old PRs back.
    static func belongs(_ pr: PullRequestStatus, to s: BranchSession, lookedUpIn repo: ForgeRepository,
                        origin: ForgeRepository?) -> Bool {
        guard let head = pr.headRepository?.lowercased() else { return false }
        let heads = Set([repo.repository.lowercased(), origin?.repository.lowercased()].compactMap { $0 })
        guard heads.contains(head) else { return false }
        if let closed = pr.closedAt, let began = s.createdAt, closed < began { return false }
        return true
    }
}

extension PullRequestsModel {
    /// The decoder for the cache's JSON (dates as ISO 8601).
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
