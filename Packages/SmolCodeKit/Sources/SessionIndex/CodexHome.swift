import AppCore
import Foundation
import ReadModel

/// Where Codex keeps its Sessions (`~/.codex`, codex-facts). Read-only.
public struct CodexHome: TranscriptSource {
    public let harness = Harness.codex
    /// `<home>/sessions`, symlink-resolved like the stored paths.
    public let folder: URL
    /// Names given in Codex, one line each time a thread is named.
    public let names: URL?
    /// One empty `<thread ID>.lock` for every thread some Codex has open.
    let locks: URL

    public init(_ home: URL) {
        let home = home.resolvingSymlinksInPath()
        folder = home.appending(path: "sessions")
        names = home.appending(path: "session_index.jsonl")
        locks = home.appending(path: "thread-writer-locks")
    }

    public func holds(_ url: URL) -> Bool { threadID(of: url) != nil && url.path.hasPrefix(folder.path + "/") }

    /// Every thread's latest file. A revert leaves the thread's earlier ones in place.
    public func files() -> [URL] {
        var latest: [String: URL] = [:]
        for found in CodexRollout.files(in: folder) {
            let url = found.resolvingSymlinksInPath()
            guard let thread = threadID(of: url) else { continue }
            if let other = latest[thread], isLater(other, than: url) { continue }
            latest[thread] = url
        }
        return Array(latest.values)
    }

    public func threadID(of url: URL) -> String? { CodexRollout.threadID(of: url) }
    public func isLater(_ url: URL, than other: URL) -> Bool { CodexRollout.fileID(of: url) > CodexRollout.fileID(of: other) }

    /// Its first line says whether it's a Session of the user's.
    public func look(at url: URL) -> FirstLook? {
        CodexRollout.read(url).map {
            // Not the file's own date: a revert makes a new file.
            FirstLook(cwd: $0.cwd, branch: $0.branch, bornAt: threadID(of: url).flatMap(CodexRollout.created),
                      isAutomated: $0.isAutomated, parentThreadID: $0.parentThreadID, branchPoint: $0.base?.place)
        }
    }

    /// The latest one last.
    public func readNames() -> [String: String] {
        guard let names, let data = try? Data(contentsOf: names) else { return [:] }
        return data.split(separator: 0x0A).reduce(into: [:]) { found, line in
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: line), let thread = entry["id"]?.stringValue else { return }
            found[thread] = entry["thread_name"]?.stringValue
        }
    }
}
