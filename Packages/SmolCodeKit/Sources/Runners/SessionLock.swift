import AppCore
import Darwin
import Foundation
import Processes
import Synchronization

/// Never let two processes run the same Session (docs/architecture/runners.md, "Session lock").
public protocol SessionLocking: Sendable {
    /// Takes the lock, or reports why the Session must open view-only.
    func acquire(_ session: SessionID) throws -> SessionLockResult
}

public enum SessionLockResult: Sendable {
    /// Hold the lease while the Runner's process lives; release it after the process exited.
    case acquired(SessionLease)
    case viewOnly(ViewOnlyReason)
}

/// Why a Session opens view-only (the live tail keeps working).
public enum ViewOnlyReason: Sendable, Equatable {
    /// Another app instance holds the lock file.
    case lockedByAnotherInstance
    /// A live `claude` process owns the Session ID ("running in another terminal").
    case runningElsewhere(LiveSession)
}

/// A held Session lock. Released by `release()` or on deinit; the kernel releases it if the app crashes.
public final class SessionLease: Sendable {
    public let session: SessionID
    private let fd: Mutex<Int32>

    init(session: SessionID, fd: Int32) {
        self.session = session
        self.fd = Mutex(fd)
    }

    public func release() {
        let old = fd.withLock { fd in defer { fd = -1 }; return fd }
        if old >= 0 { close(old) } // closing the only descriptor drops the flock
    }

    deinit { release() }
}

public struct SessionLockError: Error, Sendable, Equatable {
    public var operation: String
    public var code: Int32
}

/// `flock` on `<locks>/<session-id>.lock` plus a read-only check of every Account's `sessions/*.json`.
public struct FileSessionLock: SessionLocking {
    /// `~/Library/Application Support/<AppIdentity.supportFolderName>/locks`.
    public var locksDirectory: URL
    public var registry: LiveSessionRegistry

    public init(locksDirectory: URL, registry: LiveSessionRegistry = LiveSessionRegistry()) {
        self.locksDirectory = locksDirectory
        self.registry = registry
    }

    /// `O_CLOFORK` and `FD_CLOFORK` (sys/fcntl.h, from the macOS 27 SDK).
    static let openCloseOnFork: Int32 = 0x0800_0000
    static let closeOnFork: Int32 = 2

    public static var defaultLocksDirectory: URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.supportFolderName).appending(path: "locks")
    }

    public func acquire(_ session: SessionID) throws -> SessionLockResult {
        // Session IDs are UUIDs; refuse anything that could escape the folder.
        guard !session.rawValue.isEmpty,
              session.rawValue.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw SessionLockError(operation: "session id", code: EINVAL) }
        try FileManager.default.createDirectory(at: locksDirectory, withIntermediateDirectories: true)
        let path = locksDirectory.appending(path: "\(session.rawValue).lock").path
        // Close-on-fork too: a `forkpty` child (terminal Strategy) holds a copy of every descriptor until it execs,
        // and the flock belongs to the open file, so a lock released meanwhile would still look held. macOS 26
        // has no `O_CLOFORK`: set the flag right after opening (a kernel without it ignores the bit).
        let fd: Int32
        if #available(macOS 27, *) {
            fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | Self.openCloseOnFork, 0o644)
        } else {
            fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC | Self.closeOnFork) }
        }
        guard fd >= 0 else { throw SessionLockError(operation: "open", code: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { return .viewOnly(.lockedByAnotherInstance) }
            throw SessionLockError(operation: "flock", code: code)
        }
        if let owner = registry.liveOwner(of: session) {
            close(fd)
            return .viewOnly(.runningElsewhere(owner))
        }
        return .acquired(SessionLease(session: session, fd: fd))
    }
}

/// One `~/.claude/sessions/<pid>.json` entry (cli-facts, "Live sessions").
public struct LiveSession: Sendable, Equatable {
    public var pid: Int32
    public var sessionID: SessionID
    public var cwd: String?
    /// `cli` (terminal) or `sdk-cli` (headless).
    public var entrypoint: String?
    public var name: String?
    /// `idle` or `busy`.
    public var status: String?
    /// `procStart`: the process start in UTC, `ps lstart` style, whole seconds.
    public var processStart: Date?
    /// `startedAt` (ms): when the CLI registered, a few seconds after the process started.
    public var startedAt: Date?
}

/// Read-only view of the CLI's live-session registry, one folder per Account (ADR 0109). Never reads the
/// sibling `*.key` files, never writes.
public struct LiveSessionRegistry: Sendable {
    public var directories: [URL]

    public init(directories: [URL]) {
        self.directories = directories
    }

    public init(directory: URL = ClaudeConfigFolder.default.liveSessions) {
        self.init(directories: [directory])
    }

    /// Every parseable entry, live or stale.
    public func entries() -> [LiveSession] {
        let files = directories.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        // Only `<pid>.json`: `<pid>.<hash>.key` files hold secrets and are never opened.
        return files.filter { $0.pathExtension == "json" && Int32($0.deletingPathExtension().lastPathComponent) != nil }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
                return Self.entry(json)
            }
    }

    /// Entries whose process is alive with a matching start time (stale files filtered out).
    public func liveEntries() -> [LiveSession] {
        entries().filter(Self.isAlive)
    }

    /// The live process that owns `session`, if any: the pid is alive and its start time matches, because
    /// stale files stay behind after a crash.
    public func liveOwner(of session: SessionID) -> LiveSession? {
        entries().first { $0.sessionID == session && Self.isAlive($0) }
    }

    static func entry(_ json: JSONValue) -> LiveSession? {
        guard let pid = json["pid"]?.doubleValue, let id = json["sessionId"]?.stringValue else { return nil }
        return LiveSession(pid: Int32(pid), sessionID: SessionID(id), cwd: json["cwd"]?.stringValue,
                           entrypoint: json["entrypoint"]?.stringValue, name: json["name"]?.stringValue,
                           status: json["status"]?.stringValue,
                           processStart: json["procStart"]?.stringValue.flatMap(parseProcStart),
                           startedAt: json["startedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) })
    }

    public static func isAlive(_ entry: LiveSession) -> Bool {
        guard entry.pid > 0, let info = ProcessTable.info(pid: entry.pid), !info.isZombie else { return false }
        if let start = entry.processStart {
            // procStart has whole seconds; the kernel's start time has microseconds.
            let delta = info.startTime.timeIntervalSince(start)
            return delta > -1 && delta < 1
        }
        if let startedAt = entry.startedAt {
            // Registration happens after the process starts (seconds later in 2.1.332).
            let delta = startedAt.timeIntervalSince(info.startTime)
            return delta > -1 && delta < 120
        }
        return true // no start time recorded: assume it's the owner rather than risk two processes
    }

    /// `Thu Nov 26 23:28:10 2026`, in UTC (CLI 2.1.332, cli-facts).
    static func parseProcStart(_ text: String) -> Date? {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return procStartFormatter.date(from: normalized)
    }

    static func formatProcStart(_ date: Date) -> String {
        procStartFormatter.string(from: date)
    }

    /// Built once: making a `DateFormatter` was half the cost of reading the registry. Never mutated after
    /// this, and `DateFormatter` is thread-safe for parsing and formatting.
    nonisolated(unsafe) private static let procStartFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()
}
