import Darwin
import Foundation

/// One app instance per user. The launch reaper and the audit find processes by Marker across the whole
/// machine, so a second copy would kill the first copy's `claude` processes. An exclusive `flock` on a lock
/// file, held for the life of the process; the kernel releases it on exit or crash, so it never goes stale.
public final class InstanceLock: Sendable {
    private let fd: Int32

    public enum Failure: Error, Equatable { case cannotOpen(errno: Int32) }

    /// Returns nil when another process holds the lock. Throws only when the file can't be opened.
    public static func acquire(file: URL) throws -> InstanceLock? {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // CLOEXEC: a spawned `claude` must not inherit the lock and keep it after the app exits.
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw Failure.cannotOpen(errno: errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return InstanceLock(fd: fd)
    }

    private init(fd: Int32) { self.fd = fd }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
