import AppCore
import Foundation
import ReadModel

/// One folder of a harness's transcripts, and what differs between harnesses when they're indexed. Read-only. The indexer takes a list of these,
/// and never asks which harness it has.
public protocol TranscriptSource: Sendable {
    var harness: Harness { get }
    /// Symlink-resolved, as stored `session.path`s are. Two sources of a harness never have the same one.
    var folder: URL { get }
    /// Its transcripts now, one for each conversation.
    func files() -> [URL]
    /// Whether a changed file (resolved) is one of its transcripts.
    func holds(_ url: URL) -> Bool

    // For a harness that picks its conversations' IDs itself; the others name the file by the Session's ID.
    /// The conversation a file belongs to.
    func threadID(of url: URL) -> String?
    /// What the file says about itself before its lines are read as entries. Nil with a thread: not enough is written yet to say if it's a Session.
    func look(at url: URL) -> FirstLook?
    /// A conversation can go on in another file: whether `url` comes after `other`.
    func isLater(_ url: URL, than other: URL) -> Bool
    /// The file with the names given to conversations in the harness, read again when it changed.
    var names: URL? { get }
    /// Those names, by thread.
    func readNames() -> [String: String]
}

/// What a file says about itself, on top of its lines.
public struct FirstLook: Sendable {
    /// Where the conversation began. Its lines may say another folder later.
    public var cwd: String?
    public var branch: String?
    /// When the conversation was made, which may be long before the file.
    public var bornAt: Date?
    /// Not a conversation of the user's: a run or a subagent.
    public var isAutomated = false
    public var parentThreadID: String?
    /// Where it goes on from another file.
    public var branchPoint: String?
}

extension TranscriptSource {
    public func threadID(of url: URL) -> String? { nil }
    public func look(at url: URL) -> FirstLook? { nil }
    public func isLater(_ url: URL, than other: URL) -> Bool { false }
    public var names: URL? { nil }
    public func readNames() -> [String: String] { [:] }
}

/// A `projects` folder of Claude Code: `<encoded-cwd>/<session ID>.jsonl` (cli-facts).
public struct ClaudeProjects: TranscriptSource {
    public let harness = Harness.claudeCode
    public let folder: URL

    public init(_ folder: URL) { self.folder = folder.resolvingSymlinksInPath() }

    /// Directly inside each project folder. Subagent transcripts live one level deeper and are read only when their step is expanded.
    public func files() -> [URL] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).flatMap { project in
            ((try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "jsonl" }
                .map { $0.resolvingSymlinksInPath() }
        }
    }

    public func holds(_ url: URL) -> Bool { url.deletingLastPathComponent().deletingLastPathComponent().path == folder.path }
}
