import Foundation

/// An account `gh` is signed in with on a host, and its token. Tokens stay in memory, never on disk.
public struct GitHubAccount: Sendable, Equatable {
    public var login: String?
    public var token: String

    public init(login: String?, token: String) {
        self.login = login
        self.token = token
    }
}

/// Where tokens come from: `gh` in the app, a fake in tests.
public protocol GitHubTokenSource: Sendable {
    /// The host's active account first; with `others`, every other signed-in account after it.
    func accounts(host: String, others: Bool) async -> Result<[GitHubAccount], GitHubProblem>
    /// Forgets a host's tokens (GitHub refused one).
    func forget(host: String) async
}

/// Why nothing could be asked.
public enum GitHubProblem: Error, Sendable, Equatable {
    /// No `gh` found.
    case ghMissing
    /// `gh` isn't signed in on the host, or its token was refused.
    case notSignedIn(host: String)
    /// GitHub's rate limit; asks wait until then.
    case rateLimited(until: Date?)
    /// The network or GitHub failed.
    case failed(String)
}

/// Borrows `gh`'s token (ADR 0177): `gh auth token --hostname <host>` once per account and app run, like the
/// desktop app. The only process this needs; the asks themselves are HTTP.
public actor GhAuth: GitHubTokenSource {
    private let executable: URL?
    private var active: [String: GitHubAccount] = [:]
    private var rest: [String: [GitHubAccount]] = [:]

    public init(executable: URL?) {
        self.executable = executable
    }

    /// `gh` on `path` (the shell's, when read) or where installers put it.
    public static func locate(path: String?) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = (path ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "/usr/bin"]
        return dirs.lazy.map { URL(fileURLWithPath: $0).appending(path: "gh") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func accounts(host: String, others: Bool) async -> Result<[GitHubAccount], GitHubProblem> {
        guard let executable else { return .failure(.ghMissing) }
        if active[host] == nil {
            guard let token = try? await gh(executable, ["auth", "token", "--hostname", host]), !token.isEmpty else {
                return .failure(.notSignedIn(host: host))
            }
            active[host] = GitHubAccount(login: nil, token: token)
        }
        var list = [active[host]!]
        if others {
            if rest[host] == nil { rest[host] = await otherAccounts(executable, host: host) }
            list += rest[host]!.filter { $0.token != list[0].token }
        }
        return .success(list)
    }

    public func forget(host: String) {
        active[host] = nil
        rest[host] = nil
    }

    /// `gh auth status --json hosts` names the accounts; `gh auth token --user` gives each one's token.
    private func otherAccounts(_ executable: URL, host: String) async -> [GitHubAccount] {
        struct Status: Decodable {
            struct Account: Decodable { var login: String?; var active: Bool?; var state: String? }
            var hosts: [String: [Account]]
        }
        guard let json = try? await gh(executable, ["auth", "status", "--hostname", host, "--json", "hosts"]),
              let status = try? JSONDecoder().decode(Status.self, from: Data(json.utf8)) else { return [] }
        var out: [GitHubAccount] = []
        for account in status.hosts[host] ?? [] where account.active != true && account.state == "success" {
            guard let login = account.login,
                  let token = try? await gh(executable, ["auth", "token", "--hostname", host, "--user", login]),
                  !token.isEmpty else { continue }
            out.append(GitHubAccount(login: login, token: token))
        }
        return out
    }

    private func gh(_ executable: URL, _ args: [String]) async throws -> String {
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        let data = try await ShortProcess.run(executable, args, environment: env, label: "gh \(args.prefix(2).joined(separator: " "))",
                                              timeout: .seconds(15))
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Asks GitHub's GraphQL API about pull requests, many in one request (ADR 0177): the statuses of known PRs, and
/// the PRs whose head is a branch. A repository one account can't see is asked again with the host's other `gh`
/// accounts; which account sees an owner is remembered for the app run.
public actor GitHubClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let tokens: any GitHubTokenSource
    private let transport: Transport
    private let userAgent: String
    private let now: @Sendable () -> Date
    /// "host/owner" → the account that could see it.
    private var seenBy: [String: String] = [:]
    /// "host/owner" → accounts that couldn't.
    private var hiddenFrom: [String: Set<String>] = [:]
    private var limitedUntil: Date?

    /// Repositories per request: GitHub's cost is per request, not per repository (one point for 3 aliases, probed).
    static let batchSize = 40

    public init(tokens: any GitHubTokenSource, userAgent: String,
                transport: @escaping Transport = { try await URLSession.shared.data(for: $0) },
                now: @escaping @Sendable () -> Date = Date.init) {
        self.tokens = tokens
        self.transport = transport
        self.userAgent = userAgent
        self.now = now
    }

    public struct Statuses: Sendable {
        public var found: [PullRequestID: PullRequestStatus] = [:]
        /// No such PR, or no account sees its repository.
        public var missing: Set<PullRequestID> = []
        public var problem: GitHubProblem?
    }

    public struct Branches: Sendable {
        /// The PRs with each branch as their head, newest first; the repository's default branch gets none.
        public var found: [BranchQuery: [PullRequestStatus]] = [:]
        /// Each repository's default branch, as seen: not worth asking about again.
        public var defaultBranches: [ForgeRepository: String] = [:]
        public var problem: GitHubProblem?
    }

    /// The statuses of `ids`.
    public func statuses(_ ids: [PullRequestID]) async -> Statuses {
        var out = Statuses()
        for (host, group) in Dictionary(grouping: Set(ids), by: \.host) {
            let items = group.map { id in
                Item(owner: id.owner, name: id.name, body: "pullRequest(number: \(id.number)) { ...F }", key: AnyHashable(id))
            }
            let (nodes, problem) = await run(host: host, items)
            if let problem { out.problem = problem }
            for id in group {
                if let node = nodes[AnyHashable(id)], let pr = node?.pullRequest {
                    // Keyed as asked: GitHub may spell the repository in another case.
                    var status = pr.status(host: host)
                    status.id = id
                    out.found[id] = status
                } else if nodes.keys.contains(AnyHashable(id)) {
                    out.missing.insert(id)
                }
            }
        }
        return out
    }

    /// The PRs whose head is each query's branch, in its repository.
    public func pullRequests(on queries: [BranchQuery]) async -> Branches {
        var out = Branches()
        for (host, group) in Dictionary(grouping: Set(queries), by: \.repository.host) {
            let items = group.map { q in
                Item(owner: q.repository.owner, name: q.repository.name,
                     body: "defaultBranchRef { name } pullRequests(headRefName: \(Self.literal(q.branch)), first: 5, "
                         + "orderBy: {field: CREATED_AT, direction: DESC}) { nodes { ...F } }",
                     key: AnyHashable(q))
            }
            let (nodes, problem) = await run(host: host, items)
            if let problem { out.problem = problem }
            for q in group {
                guard let node = nodes[AnyHashable(q)], let repo = node else { continue }
                if let name = repo.defaultBranchRef?.name { out.defaultBranches[q.repository] = name }
                let isDefault = repo.defaultBranchRef?.name == q.branch
                out.found[q] = isDefault ? [] : (repo.pullRequests?.nodes ?? []).map { $0.status(host: host) }
            }
        }
        return out
    }

    // MARK: - Requests

    struct Item {
        var owner: String
        var name: String
        /// What to select inside `repository(…) { }`.
        var body: String
        var key: AnyHashable
    }

    /// Asks for every item, account by account, until each is answered or no account sees its repository. The
    /// result has a key for each item answered: its repository node, or nil for a repository nobody sees.
    private func run(host: String, _ items: [Item]) async -> ([AnyHashable: RepositoryNode?], GitHubProblem?) {
        if let until = limitedUntil, until > now() { return ([:], .rateLimited(until: until)) }
        var answered: [AnyHashable: RepositoryNode?] = [:]
        var pending = items
        var accounts: [GitHubAccount]
        switch await tokens.accounts(host: host, others: false) {
        case .success(let list): accounts = list
        case .failure(let p): return ([:], p)
        }
        var askedOthers = false
        var tried = Set<String>()
        var index = 0
        while !pending.isEmpty {
            if index == accounts.count {
                guard !askedOthers, case .success(let all) = await tokens.accounts(host: host, others: true) else { break }
                askedOthers = true
                accounts += all.filter { a in !accounts.contains { $0.token == a.token } }
                if index == accounts.count { break }
            }
            let account = accounts[index]
            index += 1
            let login = account.login ?? ""
            tried.insert(login)
            // An owner another account saw goes to that account; one this account didn't see isn't asked again.
            let mine = pending.filter { item in
                let owner = "\(host)/\(item.owner.lowercased())"
                if let by = seenBy[owner], by != login { return false }
                return !(hiddenFrom[owner]?.contains(login) ?? false)
            }
            for start in stride(from: 0, to: mine.count, by: Self.batchSize) {
                let batch = Array(mine[start..<min(start + Self.batchSize, mine.count)])
                let response: Response
                do {
                    response = try await send(host: host, token: account.token, batch)
                } catch let p as GitHubProblem {
                    if case .notSignedIn = p { await tokens.forget(host: host) }
                    return (answered, p)
                } catch {
                    return (answered, .failed(error.localizedDescription))
                }
                for (i, item) in batch.enumerated() {
                    let alias = "r\(i)"
                    let owner = "\(host)/\(item.owner.lowercased())"
                    if response.hiddenRepositories.contains(alias) {
                        hiddenFrom[owner, default: []].insert(login)
                    } else {
                        seenBy[owner] = login
                        answered[item.key] = .some(response.data[alias] ?? nil)
                    }
                }
            }
            pending.removeAll { answered.keys.contains($0.key) }
            // An owner seen by an account that's no longer to come goes back to any account.
            if index == accounts.count {
                for item in pending { seenBy["\(host)/\(item.owner.lowercased())"] = nil }
            }
        }
        for item in pending { answered[item.key] = .some(nil) }
        return (answered, nil)
    }

    struct Response {
        var data: [String: RepositoryNode?]
        /// Aliases whose repository GitHub said doesn't exist (or this account can't see).
        var hiddenRepositories: Set<String>
    }

    private func send(host: String, token: String, _ batch: [Item]) async throws -> Response {
        let endpoint = host == "github.com" ? "https://api.github.com/graphql" : "https://\(host)/api/graphql"
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(["query": Self.query(batch)])
        let (data, response) = try await transport(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw GitHubProblem.notSignedIn(host: host) }
        if code == 403 || code == 429 {
            let reset = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-ratelimit-reset")
                .flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
            limitedUntil = reset ?? now().addingTimeInterval(15 * 60)
            throw GitHubProblem.rateLimited(until: limitedUntil)
        }
        guard code == 200 else { throw GitHubProblem.failed("GitHub answered \(code)") }
        return try Self.parse(data)
    }

    static func query(_ batch: [Item]) -> String {
        var q = "query {\n"
        for (i, item) in batch.enumerated() {
            q += "r\(i): repository(owner: \(literal(item.owner)), name: \(literal(item.name))) { \(item.body) }\n"
        }
        return q + "}\n" + fragment
    }

    /// A GraphQL string literal (JSON's escaping is GraphQL's).
    static func literal(_ s: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(s)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    static let fragment = """
        fragment F on PullRequest {
          number title state isDraft isInMergeQueue reviewDecision mergeable mergeStateStatus
          additions deletions headRefName baseRefName createdAt closedAt
          headRepository { nameWithOwner }
          repository { nameWithOwner }
          reviewThreads(last: 100) { nodes { isResolved } }
          timelineItems(last: 1, itemTypes: [REMOVED_FROM_MERGE_QUEUE_EVENT]) {
            nodes { ... on RemovedFromMergeQueueEvent { reason } }
          }
          commits(last: 1) { nodes { commit { statusCheckRollup { state
            contexts(first: 100) {
              checkRunCountsByState { state count }
              statusContextCountsByState { state count }
              nodes { __typename ... on CheckRun { name conclusion } ... on StatusContext { context state } }
            } } } } }
        }
        """

    static func parse(_ data: Data) throws -> Response {
        struct Body: Decodable {
            /// A path holds field names and list indexes.
            enum Step: Decodable {
                case field(String), index(Int)
                init(from decoder: Decoder) throws {
                    let c = try decoder.singleValueContainer()
                    if let i = try? c.decode(Int.self) { self = .index(i) } else { self = .field(try c.decode(String.self)) }
                }
            }
            struct GraphQLError: Decodable { var type: String?; var path: [Step]?; var message: String? }
            var data: [String: RepositoryNode?]?
            var errors: [GraphQLError]?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let body = try decoder.decode(Body.self, from: data)
        if body.data == nil, let first = body.errors?.first {
            if first.type == "RATE_LIMITED" { throw GitHubProblem.rateLimited(until: nil) }
            throw GitHubProblem.failed(first.message ?? "GitHub refused the request")
        }
        // A repository this token can't see is a NOT_FOUND at its alias (FORBIDDEN when an organization's SAML
        // single sign-on hasn't authorized the token); a missing PR is a NOT_FOUND a level deeper.
        let hidden = Set((body.errors ?? []).compactMap { e -> String? in
            guard e.type == "NOT_FOUND" || e.type == "FORBIDDEN", let path = e.path, path.count == 1,
                  case .field(let alias) = path[0] else { return nil }
            return alias
        })
        return Response(data: body.data ?? [:], hiddenRepositories: hidden)
    }
}

// MARK: - The answer's shape

struct RepositoryNode: Decodable, Sendable {
    struct Ref: Decodable, Sendable { var name: String }
    struct Connection: Decodable, Sendable { var nodes: [PullRequestNode] }
    var pullRequest: PullRequestNode?
    var defaultBranchRef: Ref?
    var pullRequests: Connection?
}

struct PullRequestNode: Decodable, Sendable {
    struct Named: Decodable, Sendable { var nameWithOwner: String }
    struct Count: Decodable, Sendable { var state: String; var count: Int }
    struct Context: Decodable, Sendable {
        var __typename: String?
        var name: String?
        var conclusion: String?
        var context: String?
        var state: String?
    }
    struct Contexts: Decodable, Sendable {
        var checkRunCountsByState: [Count]?
        var statusContextCountsByState: [Count]?
        var nodes: [Context]?
    }
    struct Rollup: Decodable, Sendable { var state: String?; var contexts: Contexts? }
    struct Commit: Decodable, Sendable { var statusCheckRollup: Rollup? }
    struct CommitNode: Decodable, Sendable { var commit: Commit }
    struct Commits: Decodable, Sendable { var nodes: [CommitNode]? }
    struct Thread: Decodable, Sendable { var isResolved: Bool }
    struct Threads: Decodable, Sendable { var nodes: [Thread]? }
    struct QueueRemoval: Decodable, Sendable { var reason: String? }
    struct Timeline: Decodable, Sendable { var nodes: [QueueRemoval]? }

    var number: Int
    var title: String?
    var state: String
    var isDraft: Bool?
    var isInMergeQueue: Bool?
    var reviewDecision: String?
    var mergeable: String?
    var mergeStateStatus: String?
    var additions: Int?
    var deletions: Int?
    var headRefName: String?
    var baseRefName: String?
    var createdAt: Date?
    var closedAt: Date?
    var headRepository: Named?
    var repository: Named
    var commits: Commits?
    var reviewThreads: Threads?
    var timelineItems: Timeline?

    static let failingRuns: Set = ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"]

    func status(host: String) -> PullRequestStatus {
        let state: PullRequestStatus.State = switch self.state { case "MERGED": .merged; case "CLOSED": .closed; default: .open }
        return PullRequestStatus(
            id: PullRequestID(host: host, repository: repository.nameWithOwner, number: number),
            title: title ?? "", state: state, isDraft: isDraft ?? false, additions: additions, deletions: deletions,
            headRef: headRefName, baseRef: baseRefName, headRepository: headRepository?.nameWithOwner,
            reviewDecision: reviewDecision, mergeable: mergeable, mergeStateStatus: mergeStateStatus,
            isInMergeQueue: isInMergeQueue, checks: checks, createdAt: createdAt, closedAt: closedAt,
            unresolvedThreads: reviewThreads?.nodes.map { $0.count { !$0.isResolved } },
            // Only while it matters: open, and not queued again since.
            mergeQueueRemovalReason: state == .open && isInMergeQueue != true ? timelineItems?.nodes?.last?.reason : nil)
    }

    /// Check runs and commit statuses, counted like the desktop app's `get_status` (passing, failing, pending,
    /// skipped, cancelled).
    var checks: PullRequestStatus.Checks? {
        guard let contexts = commits?.nodes?.last?.commit.statusCheckRollup?.contexts else { return nil }
        var c = PullRequestStatus.Checks()
        for run in contexts.checkRunCountsByState ?? [] {
            switch run.state {
            case "SUCCESS", "NEUTRAL", "COMPLETED": c.passing += run.count
            case let s where Self.failingRuns.contains(s): c.failing += run.count
            case "SKIPPED": c.skipped += run.count
            case "CANCELLED", "STALE": c.cancelled += run.count
            default: c.pending += run.count
            }
        }
        for status in contexts.statusContextCountsByState ?? [] {
            switch status.state {
            case "SUCCESS": c.passing += status.count
            case "FAILURE", "ERROR": c.failing += status.count
            default: c.pending += status.count
            }
        }
        c.failingNames = (contexts.nodes ?? []).compactMap { n in
            if let name = n.name, let conclusion = n.conclusion, Self.failingRuns.contains(conclusion) { return name }
            if let context = n.context, n.state == "FAILURE" || n.state == "ERROR" { return context }
            return nil
        }
        return c
    }
}
