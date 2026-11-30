import Foundation
import Testing
@testable import Processes

struct InstanceLockTests {
    private func lockFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "instance-\(UUID().uuidString)/instance.lock")
    }

    @Test func secondCopyIsRefusedWhileTheFirstHoldsTheLock() throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = try InstanceLock.acquire(file: file)
        #expect(first != nil)
        // flock is per open file, so a second open in the same process is refused like another app would be.
        #expect(try InstanceLock.acquire(file: file) == nil)
        withExtendedLifetime(first) {}
    }

    @Test func releasingTheLockLetsTheNextCopyIn() throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var first = try InstanceLock.acquire(file: file)
        #expect(first != nil)
        first = nil
        #expect(try InstanceLock.acquire(file: file) != nil)
    }

    @Test func anotherProcessHoldingTheLockIsSeen() throws {
        let file = lockFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        // /usr/bin/lockf holds an exclusive flock on the file while `sleep` runs.
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        holder.arguments = ["-k", file.path, "/bin/sleep", "5"]
        try holder.run()
        defer { holder.terminate(); holder.waitUntilExit() }
        var refused = false
        for _ in 0..<50 {
            if try InstanceLock.acquire(file: file) == nil { refused = true; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(refused)
    }
}
