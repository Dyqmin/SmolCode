/// Under what the app keeps something that belongs to a login: the harness and its Account. Two harnesses never share one, whatever
/// their Accounts' IDs are.
public struct AccountKey: Hashable, Sendable {
    public var harness: Harness
    /// Nil: the harness's Default Account.
    public var account: Int64?

    public init(_ harness: Harness, account: Int64? = nil) { (self.harness, self.account) = (harness, account) }

    /// "codex:default", "claude-code:7": how it's stored.
    public var text: String { harness.rawValue + ":" + (account.map(String.init) ?? "default") }

    public init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let harness = Harness(rawValue: String(parts[0])), parts[1] == "default" || Int64(parts[1]) != nil else { return nil }
        self.init(harness, account: Int64(parts[1]))
    }
}
