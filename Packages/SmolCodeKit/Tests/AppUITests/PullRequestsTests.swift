import AppCore
import Foundation
import Git
import GRDB
import SessionIndex
import Testing
@testable import AppUI

/// Tokens without `gh`.
private struct Tokens: GitHubTokenSource {
    func accounts(host: String, others: Bool) async -> Result<[GitHubAccount], GitHubProblem> {
        .success([GitHubAccount(login: nil, token: "t")])
    }
    func forget(host: String) async {}
}

/// GitHub as a table of PRs (placeholder repositories), answering the client's batched GraphQL.
private struct FakePR {
    var repo: String
    var number: Int
    var title: String
    var state = "OPEN"
    var head = "feature/x"
    var headRepo: String? = nil
    var closedAt: String? = nil
}

private func client(_ prs: [FakePR]) -> GitHubClient {
    GitHubClient(tokens: Tokens(), userAgent: "Test") { request in
        let query = try JSONDecoder().decode([String: String].self, from: request.httpBody!)["query"]!
        func node(_ p: FakePR) -> String {
            let closed = p.closedAt.map { "\"\($0)\"" } ?? "null"
            return #"{"number":\#(p.number),"title":"\#(p.title)","state":"\#(p.state)","isDraft":false,"additions":3,"deletions":1,"headRefName":"\#(p.head)","baseRefName":"main","repository":{"nameWithOwner":"\#(p.repo)"},"headRepository":{"nameWithOwner":"\#(p.headRepo ?? p.repo)"},"createdAt":"2026-11-01T00:00:00Z","closedAt":\#(closed)}"#
        }
        var data: [String] = []
        for line in query.split(separator: "\n") {
            guard let m = try /r(\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\) \{ (.*) \}/.firstMatch(in: String(line)) else { continue }
            let repo = "\(m.2)/\(m.3)", sel = String(m.4)
            if let n = sel.firstMatch(of: /pullRequest\(number: (\d+)\)/).map({ Int($0.1)! }) {
                data.append(#""r\#(m.1)": {"pullRequest": \#(prs.first { $0.repo == repo && $0.number == n }.map(node) ?? "null")}"#)
            } else if let b = sel.firstMatch(of: /headRefName: "([^"]+)"/).map({ String($0.1) }) {
                let nodes = prs.filter { $0.repo == repo && $0.head == b }.map(node).joined(separator: ",")
                data.append(#""r\#(m.1)": {"defaultBranchRef": {"name": "main"}, "pullRequests": {"nodes": [\#(nodes)]}}"#)
            }
        }
        let body = "{\"data\": {\(data.joined(separator: ","))}}"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// A Session row as the indexer leaves it, with its folder and branches.
private func addSession(_ store: SessionIndexStore, _ id: String, cwd: String = "/nowhere", branches: String? = nil,
                        createdAt: Date = Date(timeIntervalSince1970: 1_790_000_000)) throws {
    try store.db.write { db in
        try db.execute(sql: """
            INSERT INTO session (id, path, encodedFolder, size, inode, mtime, readOffset, lastSeenOffset, dirty, relocated,
                                 cwd, branches, createdAt, lastActivityAt)
            VALUES (?, ?, 'f', 0, 0, ?, 0, 0, 0, 0, ?, ?, ?, ?)
            """, arguments: [id, "/tmp/\(id).jsonl", Date(), cwd, branches, createdAt, Date()])
    }
}

/// A checkout whose `origin` is the placeholder repository.
private func checkout() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "pr-model-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir.appending(path: ".git"), withIntermediateDirectories: true)
    try "[remote \"origin\"]\n\turl = git@github.com:acme/webapp.git\n".write(to: dir.appending(path: ".git/config"), atomically: true, encoding: .utf8)
    return dir
}

@MainActor
private func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
struct PullRequestsModelTests {
    @Test func aNewLinkIsAskedAboutAndTitlesTheTranscriptsLinks() async throws {
        let store = try SessionIndexStore()
        try addSession(store, "s1")
        let url = "https://github.com/acme/webapp/pull/7701"
        try await store.db.write { db in
            try db.execute(sql: "INSERT INTO session_pr VALUES ('s1', ?, 'acme/webapp', 7701, 'link', ?)", arguments: [url, Date()])
        }
        let model = PullRequestsModel(store: store, client: client([FakePR(repo: "acme/webapp", number: 7701, title: "Fix the login")]))
        model.start()
        await waitFor { model.bySession["s1"]?.first?.status != nil }
        let item = try #require(model.bySession["s1"]?.first)
        #expect(item.status?.title == "Fix the login")
        #expect(item.status?.additions == 3)
        #expect(PullRequestDirectory.shared.info(for: url)?.title == "Fix the login")
        #expect(model.titlesVersion > 0)
    }

    @Test func aTurnsEndFindsThePullRequestOfItsBranchButNotOldOrForeignOnes() async throws {
        let store = try SessionIndexStore()
        let repo = try checkout()
        defer { try? FileManager.default.removeItem(at: repo) }
        let began = Date(timeIntervalSince1970: 1_790_000_000)  // 2026-09-21
        try addSession(store, "s1", cwd: repo.path, branches: "main\nfeature/x", createdAt: began)
        let model = PullRequestsModel(store: store, client: client([
            FakePR(repo: "acme/webapp", number: 12, title: "Feature X"),
            FakePR(repo: "acme/webapp", number: 3, title: "Old X", state: "MERGED", closedAt: "2025-01-01T00:00:00Z"),
            FakePR(repo: "acme/webapp", number: 4, title: "Someone's X", headRepo: "someone/webapp"),
            FakePR(repo: "acme/webapp", number: 5, title: "Release", head: "main"),
        ]))
        model.start()
        await model.refreshNow(SessionID("s1"))
        // No waiting: `get_status` answers from this as soon as the refresh returns.
        let items = try #require(model.bySession["s1"])
        #expect(items.map(\.number) == [12])
        #expect(items.first?.source == "branch")
        #expect(items.first?.status?.title == "Feature X")
    }

    /// Indexed just before the call: nothing has told the model about it yet (ADR 0217).
    @Test func aRefreshSeesALinkIndexedJustBefore() async throws {
        let store = try SessionIndexStore()
        try addSession(store, "s1")
        try await store.db.write { db in
            try db.execute(sql: "INSERT INTO session_pr VALUES ('s1', 'https://github.com/acme/webapp/pull/7702', 'acme/webapp', 7702, 'link', ?)", arguments: [Date()])
        }
        let model = PullRequestsModel(store: store, client: client([FakePR(repo: "acme/webapp", number: 7702, title: "New")]))
        await model.refreshNow(SessionID("s1"))
        #expect(model.bySession["s1"]?.first?.status?.title == "New")
    }

    @Test func getStatusAnswersLikeTheDesktopApp() throws {
        let open = PullRequestStatus(
            id: PullRequestID(host: "github.com", repository: "acme/webapp", number: 12), title: "Feature X", state: .open,
            isDraft: true, headRef: "feature/x", baseRef: "main", reviewDecision: "REVIEW_REQUIRED", mergeable: "MERGEABLE",
            isInMergeQueue: false, checks: .init(passing: 2, failing: 1, failingNames: ["lint"]), unresolvedThreads: 3,
            mergeQueueRemovalReason: "failed checks")
        let merged = PullRequestStatus(id: PullRequestID(host: "github.com", repository: "acme/webapp", number: 9),
                                       title: "Earlier", state: .merged, checks: .init(passing: 4))
        let items = [
            PullRequestsModel.Item(url: merged.id.url, repository: "acme/webapp", number: 9, source: "link", status: merged),
            PullRequestsModel.Item(url: open.id.url, repository: "acme/webapp", number: 12, source: "link", status: open),
        ]
        let report = try JSONSerialization.jsonObject(with: Data(PullRequestReport.text(items, problem: nil).utf8)) as! [String: Any]
        #expect(report["bound"] as? Bool == true)
        let pr = try #require(report["pr"] as? [String: Any])
        #expect(pr["number"] as? Int == 12)
        #expect(pr["state"] as? String == "open")
        #expect(pr["draft"] as? Bool == true)
        #expect(pr["head"] as? String == "feature/x")
        let checks = try #require(report["checks"] as? [String: Any])
        #expect(checks["failing"] as? Int == 1)
        #expect(checks["failingChecks"] as? [String] == ["lint"])
        #expect(report["reviewDecision"] as? String == "REVIEW_REQUIRED")
        #expect(report["unresolvedReviewThreads"] as? Int == 3)
        #expect((report["mergeQueue"] as? [String: Any])?["removedReason"] as? String == "failed checks")
        let others = try #require(report["otherBoundPrs"] as? [[String: Any]])
        #expect(others.first?["checks"] as? String == "passed")

        let named = try JSONSerialization.jsonObject(with: Data(PullRequestReport.text(
            items, url: "https://github.com/Acme/webapp/pull/9/files", problem: nil).utf8)) as! [String: Any]
        #expect((named["pr"] as? [String: Any])?["number"] as? Int == 9)
        #expect((named["otherBoundPrs"] as? [[String: Any]])?.first?["number"] as? Int == 12)
        let stranger = try JSONSerialization.jsonObject(with: Data(PullRequestReport.text(
            items, url: "https://github.com/acme/webapp/pull/404", problem: nil).utf8)) as! [String: Any]
        #expect(stranger["bound"] as? Bool == false)
        #expect((stranger["otherBoundPrs"] as? [[String: Any]])?.count == 2)

        let none = try JSONSerialization.jsonObject(with: Data(PullRequestReport.text([], problem: .ghMissing).utf8)) as! [String: Any]
        #expect(none["bound"] as? Bool == false)
        #expect((none["error"] as? String)?.contains("gh") == true)
        let unanswered = [PullRequestsModel.Item(url: open.id.url, repository: "acme/webapp", number: 12, source: "link", status: nil)]
        let pending = try JSONSerialization.jsonObject(with: Data(PullRequestReport.text(unanswered, problem: nil).utf8)) as! [String: Any]
        #expect((pending["checks"] as? [String: Any])?["available"] as? Bool == false)
    }

    @Test func aSessionsBadgeShowsItsMostActivePullRequest() {
        func item(_ state: PullRequestStatus.State?, draft: Bool = false) -> PullRequestsModel.Item {
            let id = PullRequestID(host: "github.com", repository: "acme/webapp", number: Int.random(in: 1...9999))
            return PullRequestsModel.Item(url: id.url, repository: id.repository, number: id.number, source: "link",
                                          status: state.map { PullRequestStatus(id: id, title: "T", state: $0, isDraft: draft) })
        }
        #expect(PullRequestLook.summary([item(.merged), item(.open)]) == .open)
        #expect(PullRequestLook.summary([item(.merged), item(.open, draft: true)]) == .draft)
        #expect(PullRequestLook.summary([item(.closed), item(.merged)]) == .merged)
        #expect(PullRequestLook.summary([item(nil)]) == .unknown)
        #expect(SessionRow.pullRequestsLabel([item(.merged), item(.open)]) == ", 2 pull requests, open")
    }
}
