import Foundation

/// A pull request (or merge request) a Session touched or links to: from the CLI's `pr-link` lines (cli-facts,
/// "pr-link") or a link in Claude's text. What the transcript knows; a title and state come from a forge, later
/// through the PR App tools (ADR 0153).
public struct PullRequestRef: Sendable, Hashable {
    /// "acme/webapp".
    public var repository: String
    public var number: Int
    public var url: String

    public init(repository: String, number: Int, url: String) {
        self.repository = repository
        self.number = number
        self.url = url
    }

    /// "acme/webapp#4521", as Claude and the desktop app write it.
    public var reference: String { "\(repository)#\(number)" }
}

public enum PullRequests {
    /// A pull request link: `https://<host>/<owner>/<repo>/pull/<n>` (GitHub, GitHub Enterprise) or
    /// `https://<host>/<group…>/<repo>/-/merge_requests/<n>` (GitLab). Anything after the number (`/files`,
    /// `#issuecomment-…`) is allowed; the ref's URL drops it.
    public static func ref(_ url: URL) -> PullRequestRef? {
        guard url.scheme == "https" || url.scheme == "http", let host = url.host() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if let i = parts.firstIndex(of: "merge_requests"), i >= 3, parts[i - 1] == "-", i + 1 < parts.count, let n = Int(parts[i + 1]) {
            let repo = parts[..<(i - 1)].joined(separator: "/")
            return PullRequestRef(repository: repo, number: n, url: "https://\(host)/\(repo)/-/merge_requests/\(n)")
        }
        if parts.count >= 4, parts[2] == "pull", let n = Int(parts[3]) {
            let repo = "\(parts[0])/\(parts[1])"
            return PullRequestRef(repository: repo, number: n, url: "https://\(host)/\(repo)/pull/\(n)")
        }
        return nil
    }

    /// The pull request a shell command opened: `gh pr create` prints its URL on a line of its own. Codex has no
    /// `pr-link` lines (ADR 0177).
    static func created(by script: String, output: String) -> PullRequestRef? {
        guard script.contains("pr create"), script.contains(/\bgh\b[^\n;|&]*\bpr\s+create\b/) else { return nil }
        return output.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.contains(" ") }.compactMap { ref($0) }.first
    }

    public static func ref(_ string: String) -> PullRequestRef? { URL(string: string).flatMap(ref) }
}
