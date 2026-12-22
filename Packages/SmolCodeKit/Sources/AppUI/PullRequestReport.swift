import AppCore
import Foundation
import Git

/// `get_status`'s answer (ADR 0178), shaped like the desktop app's (`bound`, `pr`, `checks`, `reviewDecision`,
/// mergeability, `otherBoundPrs`; cli-facts, "Desktop app tool surface"), without its CI monitor switches.
enum PullRequestReport {
    /// The bound PR is the one `url` names, else the newest open one, else the newest; the rest are `otherBoundPrs`.
    static func text(_ items: [PullRequestsModel.Item], url: String? = nil, problem: GitHubProblem?) -> String {
        if let url, !url.isEmpty {
            guard let named = items.first(where: { same($0.url, url) }) else {
                var out: [String: JSONValue] = [
                    "bound": false, "note": "That URL isn't one of this session's pull requests; otherBoundPrs lists those.",
                ]
                if !items.isEmpty { out["otherBoundPrs"] = .array(items.map(other)) }
                return encode(.object(out))
            }
            return report(named, among: items, problem: problem)
        }
        guard let bound = items.last(where: { $0.status?.state == .open }) ?? items.last else {
            var out: [String: JSONValue] = [
                "bound": false,
                "note": .string("No pull request is bound to this session. The app binds one this session opens (gh pr create) "
                    + "and one whose head is a branch this session worked on."),
            ]
            if let problem { out["error"] = .string(describe(problem)) }
            return encode(.object(out))
        }
        return report(bound, among: items, problem: problem)
    }

    /// The same PR, whatever follows the number and however the repository is cased.
    private static func same(_ a: String, _ b: String) -> Bool {
        guard let x = PullRequestID(url: a), let y = PullRequestID(url: b) else { return a == b }
        return x.url.lowercased() == y.url.lowercased()
    }

    private static func report(_ bound: PullRequestsModel.Item, among items: [PullRequestsModel.Item],
                               problem: GitHubProblem?) -> String {
        var out: [String: JSONValue] = ["bound": true, "pr": pr(bound)]
        if let s = bound.status {
            out["checks"] = checks(s.checks)
            if let v = s.reviewDecision { out["reviewDecision"] = .string(v) }
            if let v = s.mergeable { out["mergeable"] = .string(v) }
            if let v = s.mergeStateStatus { out["mergeStateStatus"] = .string(v) }
            if let v = s.unresolvedThreads { out["unresolvedReviewThreads"] = .number(Double(v)) }
            if let v = s.isInMergeQueue {
                var queue: [String: JSONValue] = ["queued": .bool(v)]
                if let why = s.mergeQueueRemovalReason { queue["removedReason"] = .string(why) }
                out["mergeQueue"] = .object(queue)
            }
        } else {
            out["checks"] = ["available": false,
                             "error": .string(problem.map(describe) ?? "GitHub hasn't answered for this pull request yet.")]
        }
        let others = items.filter { $0.url != bound.url }
        if !others.isEmpty { out["otherBoundPrs"] = .array(others.map(other)) }
        return encode(.object(out))
    }

    private static func pr(_ item: PullRequestsModel.Item) -> JSONValue {
        var pr: [String: JSONValue] = ["number": .number(Double(item.number)), "url": .string(item.url),
                                       "repo": .string(item.repository), "host": .string(item.host)]
        if let s = item.status {
            pr["title"] = .string(s.title)
            pr["state"] = .string(s.state.rawValue)
            pr["draft"] = .bool(s.isDraft)
            if let v = s.baseRef { pr["base"] = .string(v) }
            if let v = s.headRef { pr["head"] = .string(v) }
        }
        return .object(pr)
    }

    private static func checks(_ c: PullRequestStatus.Checks?) -> JSONValue {
        let c = c ?? PullRequestStatus.Checks()
        return ["available": true, "passing": .number(Double(c.passing)), "failing": .number(Double(c.failing)),
                "pending": .number(Double(c.pending)), "skipped": .number(Double(c.skipped)),
                "cancelled": .number(Double(c.cancelled)), "failingChecks": .array(c.failingNames.map { .string($0) })]
    }

    private static func other(_ item: PullRequestsModel.Item) -> JSONValue {
        var o: [String: JSONValue] = ["number": .number(Double(item.number)), "repo": .string(item.repository),
                                      "url": .string(item.url)]
        if let s = item.status {
            o["state"] = .string(s.state.rawValue)
            o["title"] = .string(s.title)
            o["checks"] = .string(summary(s.checks))
        }
        return .object(o)
    }

    /// One word for a PR's checks, as the desktop app's `otherBoundPrs` give it.
    static func summary(_ c: PullRequestStatus.Checks?) -> String {
        guard let c, c.passing + c.failing + c.pending > 0 else { return "none" }
        if c.failing > 0 { return "failed" }
        if c.pending > 0 { return "pending" }
        return "passed"
    }

    static func describe(_ problem: GitHubProblem) -> String {
        switch problem {
        case .ghMissing: "The GitHub CLI (gh) isn't installed, so the app can't ask GitHub."
        case .notSignedIn(let host): "gh isn't signed in on \(host); the user can run gh auth login."
        case .rateLimited: "GitHub's rate limit is reached; the app asks again later."
        case .failed(let why): "Couldn't ask GitHub: \(why)"
        }
    }

    private static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
