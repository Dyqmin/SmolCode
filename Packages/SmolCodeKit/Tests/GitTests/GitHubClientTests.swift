import Foundation
import Synchronization
import Testing
@testable import Git

/// Tokens without `gh`: one active account, and others when asked.
private struct FakeTokens: GitHubTokenSource {
    var active = GitHubAccount(login: nil, token: "work")
    var others: [GitHubAccount] = []
    func accounts(host: String, others all: Bool) async -> Result<[GitHubAccount], GitHubProblem> {
        .success([active] + (all ? others : []))
    }
    func forget(host: String) async {}
}

/// Answers GraphQL requests from a table: per token, which owners it sees and their PRs.
private final class FakeGitHub: Sendable {
    struct PR { var repo: String; var number: Int; var title: String; var state = "OPEN"; var head = "feature"; var extra = "" }
    let visible: [String: Set<String>]  // token → owners it sees
    let prs: [PR]
    let defaultBranch = "main"
    let requests = Mutex<[(token: String, query: String)]>([])

    init(visible: [String: Set<String>], prs: [PR]) {
        self.visible = visible
        self.prs = prs
    }

    func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let token = String(request.value(forHTTPHeaderField: "Authorization")!.dropFirst("bearer ".count))
        let body = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
        let query = body["query"]!
        requests.withLock { $0.append((token, query)) }
        var data: [String] = [], errors: [String] = []
        // r<i>: repository(owner: "o", name: "n") { <body> }
        let pattern = /r(\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\) \{ (.*) \}/
        for line in query.split(separator: "\n") {
            guard let m = try pattern.firstMatch(in: String(line)) else { continue }
            let alias = "r\(m.1)", repo = "\(m.2)/\(m.3)", sel = String(m.4)
            guard visible[token]?.contains(String(m.2)) == true else {
                data.append("\"\(alias)\": null")
                errors.append(#"{"type":"NOT_FOUND","path":["\#(alias)"],"message":"Could not resolve"}"#)
                continue
            }
            if let n = sel.firstMatch(of: /pullRequest\(number: (\d+)\)/).map({ Int($0.1)! }) {
                if let pr = prs.first(where: { $0.repo == repo && $0.number == n }) {
                    data.append("\"\(alias)\": {\"pullRequest\": \(node(pr))}")
                } else {
                    data.append("\"\(alias)\": {\"pullRequest\": null}")
                    errors.append(#"{"type":"NOT_FOUND","path":["\#(alias)","pullRequest"],"message":"No PR"}"#)
                }
            } else if let b = sel.firstMatch(of: /headRefName: "([^"]+)"/).map({ String($0.1) }) {
                let nodes = prs.filter { $0.repo == repo && $0.head == b }.map(node).joined(separator: ",")
                data.append("\"\(alias)\": {\"defaultBranchRef\": {\"name\": \"\(defaultBranch)\"}, \"pullRequests\": {\"nodes\": [\(nodes)]}}")
            }
        }
        let json = "{\"data\": {\(data.joined(separator: ","))}, \"errors\": [\(errors.joined(separator: ","))]}"
        return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    private func node(_ pr: PR) -> String {
        """
        {"number": \(pr.number), "title": "\(pr.title)", "state": "\(pr.state)", "isDraft": false, "additions": 6,
         "deletions": 2, "headRefName": "\(pr.head)", "baseRefName": "main", "repository": {"nameWithOwner": "\(pr.repo)"},
         "headRepository": {"nameWithOwner": "\(pr.repo)"}, "createdAt": "2026-12-01T10:00:00Z"\(pr.extra)}
        """
    }
}

private func client(_ fake: FakeGitHub, tokens: FakeTokens = FakeTokens()) -> GitHubClient {
    GitHubClient(tokens: tokens, userAgent: "Test", transport: { try await fake.transport($0) })
}

@Test func readsStatusesInOneRequest() async throws {
    let fake = FakeGitHub(visible: ["work": ["acme"]], prs: [
        .init(repo: "acme/webapp", number: 7, title: "Fix the login"),
        .init(repo: "acme/api", number: 9, title: "Add a route", state: "MERGED"),
    ])
    let ids = [PullRequestID(host: "github.com", repository: "acme/webapp", number: 7),
               PullRequestID(host: "github.com", repository: "acme/api", number: 9),
               PullRequestID(host: "github.com", repository: "acme/webapp", number: 404)]
    let result = await client(fake).statuses(ids)
    #expect(result.problem == nil)
    #expect(result.found[ids[0]]?.title == "Fix the login")
    #expect(result.found[ids[0]]?.state == .open)
    #expect(result.found[ids[1]]?.state == .merged)
    #expect(result.found[ids[0]]?.additions == 6)
    #expect(result.missing == [ids[2]])
    #expect(fake.requests.withLock { $0.count } == 1)
}

@Test func asksAnotherAccountForARepositoryTheActiveOneCantSee() async throws {
    let fake = FakeGitHub(visible: ["work": ["acme"], "personal": ["me"]], prs: [
        .init(repo: "acme/webapp", number: 1, title: "Work"),
        .init(repo: "me/tool", number: 2, title: "Mine"),
    ])
    let tokens = FakeTokens(others: [GitHubAccount(login: "me", token: "personal")])
    let gh = client(fake, tokens: tokens)
    let work = PullRequestID(host: "github.com", repository: "acme/webapp", number: 1)
    let mine = PullRequestID(host: "github.com", repository: "me/tool", number: 2)
    let first = await gh.statuses([work, mine])
    #expect(first.found[work]?.title == "Work")
    #expect(first.found[mine]?.title == "Mine")
    #expect(fake.requests.withLock { $0.map(\.token) } == ["work", "personal"])
    // The next time, each owner goes straight to the account that saw it.
    fake.requests.withLock { $0 = [] }
    _ = await gh.statuses([work, mine])
    let second = fake.requests.withLock { $0 }
    #expect(second.count == 2)
    #expect(second.first { $0.token == "work" }?.query.contains(#"owner: "me""#) == false)
}

@Test func aRepositoryNobodySeesIsMissing() async throws {
    let fake = FakeGitHub(visible: ["work": ["acme"]], prs: [])
    let hidden = PullRequestID(host: "github.com", repository: "secret/thing", number: 3)
    let result = await client(fake).statuses([hidden])
    #expect(result.missing == [hidden])
    #expect(result.found.isEmpty)
}

@Test func findsPullRequestsByHeadBranchButNotOnTheDefaultBranch() async throws {
    let fake = FakeGitHub(visible: ["work": ["acme"]], prs: [
        .init(repo: "acme/webapp", number: 12, title: "Feature", head: "feature/x"),
        .init(repo: "acme/webapp", number: 13, title: "Release", head: "main"),
    ])
    let repo = ForgeRepository(host: "github.com", repository: "acme/webapp")
    let feature = BranchQuery(repository: repo, branch: "feature/x")
    let main = BranchQuery(repository: repo, branch: "main")
    let none = BranchQuery(repository: repo, branch: "nothing")
    let result = await client(fake).pullRequests(on: [feature, main, none])
    #expect(result.found[feature]?.map(\.id.number) == [12])
    #expect(result.found[main] == [])
    #expect(result.found[none] == [])
}

@Test func countsChecksLikeTheDesktopApp() async throws {
    let rollup = """
        , "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE", "contexts": {
          "checkRunCountsByState": [{"state": "SUCCESS", "count": 3}, {"state": "FAILURE", "count": 1},
            {"state": "IN_PROGRESS", "count": 2}, {"state": "SKIPPED", "count": 1}, {"state": "CANCELLED", "count": 1}],
          "statusContextCountsByState": [{"state": "ERROR", "count": 1}, {"state": "PENDING", "count": 1}],
          "nodes": [{"__typename": "CheckRun", "name": "lint", "conclusion": "FAILURE"},
            {"__typename": "CheckRun", "name": "test", "conclusion": "SUCCESS"},
            {"__typename": "StatusContext", "context": "ci/deploy", "state": "ERROR"}]}}}}]}
        """
    let fake = FakeGitHub(visible: ["work": ["acme"]], prs: [.init(repo: "acme/webapp", number: 5, title: "T", extra: rollup)])
    let id = PullRequestID(host: "github.com", repository: "acme/webapp", number: 5)
    let checks = try #require(await client(fake).statuses([id]).found[id]?.checks)
    #expect(checks == PullRequestStatus.Checks(passing: 3, failing: 2, pending: 3, skipped: 1, cancelled: 1,
                                               failingNames: ["lint", "ci/deploy"]))
}

@Test func readsUnresolvedThreadsAndWhyItLeftTheMergeQueue() async throws {
    let extra = """
        , "isInMergeQueue": false, "reviewThreads": {"nodes": [{"isResolved": false}, {"isResolved": true}, {"isResolved": false}]},
        "timelineItems": {"nodes": [{"reason": "failed checks"}]}
        """
    let fake = FakeGitHub(visible: ["work": ["acme"]], prs: [
        .init(repo: "acme/webapp", number: 5, title: "T", extra: extra),
        .init(repo: "acme/webapp", number: 6, title: "M", state: "MERGED", extra: extra),
    ])
    let open = PullRequestID(host: "github.com", repository: "acme/webapp", number: 5)
    let merged = PullRequestID(host: "github.com", repository: "acme/webapp", number: 6)
    let found = await client(fake).statuses([open, merged]).found
    #expect(found[open]?.unresolvedThreads == 2)
    #expect(found[open]?.mergeQueueRemovalReason == "failed checks")
    #expect(found[merged]?.mergeQueueRemovalReason == nil)
}

@Test func aRefusedTokenAndTheRateLimitAreProblems() async throws {
    let refused = GitHubClient(tokens: FakeTokens(), userAgent: "Test") { request in
        (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
    }
    let id = PullRequestID(host: "github.com", repository: "acme/webapp", number: 1)
    #expect(await refused.statuses([id]).problem == .notSignedIn(host: "github.com"))
    let limited = GitHubClient(tokens: FakeTokens(), userAgent: "Test") { request in
        (Data(), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil,
                                 headerFields: ["x-ratelimit-reset": "2000000000"])!)
    }
    #expect(await limited.statuses([id]).problem == .rateLimited(until: Date(timeIntervalSince1970: 2_000_000_000)))
}

@Test func parsesPullRequestURLsAndRemotes() {
    #expect(PullRequestID(url: "https://github.com/acme/webapp/pull/42/files")
            == PullRequestID(host: "github.com", repository: "acme/webapp", number: 42))
    #expect(PullRequestID(url: "https://gitlab.com/acme/webapp/-/merge_requests/3") == nil)
    let expected = ForgeRepository(host: "github.com", repository: "acme/webapp")
    for remote in ["git@github.com:acme/webapp.git", "https://github.com/acme/webapp", "https://github.com/acme/webapp.git/",
                   "ssh://git@github.com/acme/webapp.git", "github.com:acme/webapp"] {
        #expect(ForgeRepository(remoteURL: remote) == expected, "\(remote)")
    }
    #expect(ForgeRepository(remoteURL: "/srv/git/webapp.git") == nil)
    let config = """
        [core]
        \tbare = false
        [remote "upstream"]
        \turl = git@github.com:other/webapp.git
        [remote "origin"]
        \turl = git@github.com:acme/webapp.git
        \tfetch = +refs/heads/*:refs/remotes/origin/*
        """
    #expect(GitRepo.remoteURL("origin", inConfig: config) == "git@github.com:acme/webapp.git")
    #expect(GitRepo.remoteURL("fork", inConfig: config) == nil)
}

@Test func readsAWorktreesRemoteFromTheMainRepository() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "GitHubTests-\(UUID().uuidString)")
    let main = dir.appending(path: "main/.git"), wt = dir.appending(path: "main/.git/worktrees/wt")
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try "[remote \"origin\"]\n\turl = https://github.com/acme/webapp.git\n".write(to: main.appending(path: "config"), atomically: true, encoding: .utf8)
    try "ref: refs/heads/feature\n".write(to: wt.appending(path: "HEAD"), atomically: true, encoding: .utf8)
    try "../..\n".write(to: wt.appending(path: "commondir"), atomically: true, encoding: .utf8)
    let checkout = dir.appending(path: "wt")
    try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
    try "gitdir: \(wt.path)\n".write(to: checkout.appending(path: ".git"), atomically: true, encoding: .utf8)
    let repo = try #require(GitRepo.find(containing: checkout))
    #expect(repo.remoteURL() == "https://github.com/acme/webapp.git")
    #expect(repo.currentBranch == "feature")
}
