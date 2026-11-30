import Foundation

/// Spots automated runs (ADR 0038, hidden): Sessions whose cwd is inside a temp folder. Claude sessions start
/// `claude -p` from their scratchpad (`/tmp/claude-<uid>/<project folder>/<session id>/scratchpad/…`), and those
/// runs inherit the parent's `entrypoint`, so the folder is the only reliable sign (cli-facts, "Entrypoint").
/// Pure, so it's tested without a database.
public enum RunClassifier {
    public struct Result: Equatable, Sendable {
        public var isRun: Bool
        /// The first path component that looks like a Session ID (a UUID), if any.
        public var parentId: String?
    }

    static let tempRoots = ["/tmp", "/var/folders", "/private/tmp", "/private/var/folders"]

    public static func classify(cwd: String?) -> Result {
        guard let cwd else { return Result(isRun: false, parentId: nil) }
        let path = PathNormalizer.normalize(cwd)
        guard tempRoots.contains(where: { PathNormalizer.isSameOrAncestor($0, of: path) && path != $0 }) else {
            return Result(isRun: false, parentId: nil)
        }
        let parent = path.split(separator: "/").first { UUID(uuidString: String($0)) != nil }.map { String($0).lowercased() }
        return Result(isRun: true, parentId: parent)
    }

    static func apply(to record: inout SessionRecord) {
        let run = classify(cwd: record.cwd)
        record.isRun = run.isRun
        // A run never names itself as its parent.
        record.runParentId = run.parentId == record.id ? nil : run.parentId
    }
}
