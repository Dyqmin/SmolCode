import Foundation

/// A pull request on a forge: host, repository and number (ADR 0177). Its URL is the canonical one the CLI's
/// `pr-link` lines and `PullRequestRef` (ReadModel) use.
public struct PullRequestID: Sendable, Hashable, Codable, CustomStringConvertible {
    /// "github.com", or a GitHub Enterprise host.
    public var host: String
    /// "acme/webapp".
    public var repository: String
    public var number: Int

    public init(host: String, repository: String, number: Int) {
        self.host = host.lowercased()
        self.repository = repository
        self.number = number
    }

    /// A GitHub pull request URL (`https://<host>/<owner>/<repo>/pull/<n>`, anything after the number allowed).
    /// Nil for anything else, a GitLab merge request included: only GitHub is asked (ADR 0177).
    public init?(url: String) {
        guard let u = URL(string: url), u.scheme == "https" || u.scheme == "http", let host = u.host() else { return nil }
        let parts = u.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[2] == "pull", let n = Int(parts[3]) else { return nil }
        self.init(host: host, repository: "\(parts[0])/\(parts[1])", number: n)
    }

    public var url: String { "https://\(host)/\(repository)/pull/\(number)" }
    public var owner: String { String(repository.prefix { $0 != "/" }) }
    public var name: String { String(repository.drop { $0 != "/" }.dropFirst()) }
    public var description: String { "\(repository)#\(number)" }
}

/// What the forge last said about a pull request (ADR 0177): enough for the sidebar's badge and popover, the
/// transcript's link titles and the `get_status` App tool (ADR 0178). When it was asked is the caller's to keep: an
/// unchanged answer is then equal to the last one.
public struct PullRequestStatus: Sendable, Codable, Equatable {
    public enum State: String, Sendable, Codable { case open, merged, closed }

    public var id: PullRequestID
    public var title: String
    public var state: State
    public var isDraft: Bool
    public var additions: Int?
    public var deletions: Int?
    public var headRef: String?
    public var baseRef: String?
    /// "owner/repo" of the head branch; nil when the fork it came from is gone.
    public var headRepository: String?
    /// GitHub's `reviewDecision`: APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED, or nil.
    public var reviewDecision: String?
    /// GitHub's `mergeable` (MERGEABLE, CONFLICTING, UNKNOWN) and `mergeStateStatus` (CLEAN, BLOCKED, BEHIND, …).
    public var mergeable: String?
    public var mergeStateStatus: String?
    public var isInMergeQueue: Bool?
    /// The head commit's checks; nil when GitHub reported none.
    public var checks: Checks?
    public var createdAt: Date?
    public var closedAt: Date?
    /// Review threads nobody resolved, among the newest 100; nil in an answer kept from before this was asked.
    public var unresolvedThreads: Int?
    /// Why GitHub took an open PR out of the merge queue, when it did and the PR isn't queued again.
    public var mergeQueueRemovalReason: String?

    public struct Checks: Sendable, Codable, Equatable {
        public var passing = 0
        public var failing = 0
        public var pending = 0
        public var skipped = 0
        public var cancelled = 0
        /// Names of the failing checks (at most the first 100 contexts are read).
        public var failingNames: [String] = []

        public init(passing: Int = 0, failing: Int = 0, pending: Int = 0, skipped: Int = 0, cancelled: Int = 0,
                    failingNames: [String] = []) {
            self.passing = passing
            self.failing = failing
            self.pending = pending
            self.skipped = skipped
            self.cancelled = cancelled
            self.failingNames = failingNames
        }
    }

    public init(id: PullRequestID, title: String, state: State, isDraft: Bool = false, additions: Int? = nil,
                deletions: Int? = nil, headRef: String? = nil, baseRef: String? = nil, headRepository: String? = nil,
                reviewDecision: String? = nil, mergeable: String? = nil, mergeStateStatus: String? = nil,
                isInMergeQueue: Bool? = nil, checks: Checks? = nil, createdAt: Date? = nil, closedAt: Date? = nil,
                unresolvedThreads: Int? = nil, mergeQueueRemovalReason: String? = nil) {
        self.id = id
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.additions = additions
        self.deletions = deletions
        self.headRef = headRef
        self.baseRef = baseRef
        self.headRepository = headRepository
        self.reviewDecision = reviewDecision
        self.mergeable = mergeable
        self.mergeStateStatus = mergeStateStatus
        self.isInMergeQueue = isInMergeQueue
        self.checks = checks
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.unresolvedThreads = unresolvedThreads
        self.mergeQueueRemovalReason = mergeQueueRemovalReason
    }

    /// Merged or closed: not asked again on a refresh (a reopened PR is caught by its Session's next turn).
    public var isFinal: Bool { state != .open }
}

/// A repository on a forge, from a git remote URL (`git@github.com:acme/webapp.git`,
/// `https://github.com/acme/webapp`, `ssh://git@host/acme/webapp.git`).
public struct ForgeRepository: Sendable, Hashable {
    public var host: String
    public var repository: String

    public init(host: String, repository: String) {
        self.host = host.lowercased()
        self.repository = repository
    }

    public init?(remoteURL raw: String) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let host: String, path: String
        if let url = URL(string: s), let h = url.host(), url.scheme != nil {
            host = h
            path = url.path()
        } else if let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") {
            // scp-like: [user@]host:owner/repo
            let left = s[..<colon]
            host = String(left.split(separator: "@").last ?? left)
            path = String(s[s.index(after: colon)...])
        } else {
            return nil
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, !host.isEmpty else { return nil }
        self.init(host: host, repository: "\(parts[0])/\(parts[1])")
    }

    public var owner: String { String(repository.prefix { $0 != "/" }) }
    public var name: String { String(repository.drop { $0 != "/" }.dropFirst()) }
}

/// "Which pull requests have this head branch" in one repository (ADR 0177): how a Session finds a PR it
/// didn't open itself, like the desktop app.
public struct BranchQuery: Sendable, Hashable {
    public var repository: ForgeRepository
    public var branch: String

    public init(repository: ForgeRepository, branch: String) {
        self.repository = repository
        self.branch = branch
    }
}
