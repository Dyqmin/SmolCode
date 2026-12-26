import AppCore
import Foundation
import ReadModel

/// Where Codex keeps its Sessions (`~/.codex`, codex-facts). Read-only.
public struct CodexHome: Sendable {
    /// `<home>/sessions`, symlink-resolved like the stored paths.
    let sessions: URL
    /// Names given in Codex, one line each time a thread is named.
    let names: URL
    /// One empty `<thread ID>.lock` for every thread some Codex has open.
    let locks: URL

    public init(_ home: URL) {
        let home = home.resolvingSymlinksInPath()
        sessions = home.appending(path: "sessions")
        names = home.appending(path: "session_index.jsonl")
        locks = home.appending(path: "thread-writer-locks")
    }

    func holds(_ url: URL) -> Bool { CodexRollout.threadID(of: url) != nil && url.path.hasPrefix(sessions.path + "/") }

    /// Every thread's latest file. A revert leaves the thread's earlier ones in place.
    func currentFiles() -> [URL] {
        var latest: [String: URL] = [:]
        for found in CodexRollout.files(in: sessions) {
            let url = found.resolvingSymlinksInPath()
            guard let thread = CodexRollout.threadID(of: url) else { continue }
            if let other = latest[thread], CodexRollout.fileID(of: other) > CodexRollout.fileID(of: url) { continue }
            latest[thread] = url
        }
        return Array(latest.values)
    }
}
