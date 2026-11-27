import Darwin
import Foundation
import Processes
import Synchronization

/// The pipes of a supervised headless process. stdout and stderr are each read by one small thread.
final class ProcessHeadlessConnection: HeadlessConnection {
    let stdoutLines: AsyncStream<String>
    private let process: SpawnedProcess
    private let supervisor: ProcessSupervisor
    private let stdin: FileHandle?
    private let writeQueue = DispatchQueue(label: "Runners.headless.stdin")
    private let stderrTail = Mutex(StderrState())

    private struct StderrState {
        var data = Data()
        var finished = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    static let stderrLimit = 16 * 1024

    init(process: SpawnedProcess, supervisor: ProcessSupervisor) {
        self.process = process
        self.supervisor = supervisor
        guard case .pipes(let stdin, let stdout, let stderr) = process.io else { fatalError("pipes expected") }
        self.stdin = stdin
        // A write after the child exited must fail with EPIPE, not kill the app with SIGPIPE.
        if let fd = stdin?.fileDescriptor { _ = fcntl(fd, F_SETNOSIGPIPE, 1) }

        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        stdoutLines = lines
        let pending = Mutex(Data())
        Self.readThread(name: "Runners.stdout.\(process.pid)", handle: stdout) { chunk in
            let complete = pending.withLock { buffer -> [String] in
                buffer.append(chunk)
                var lines: [String] = []
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
                return lines
            }
            for line in complete { continuation.yield(line) }
        } onEOF: {
            let rest = pending.withLock { String(decoding: $0, as: UTF8.self) }
            if !rest.isEmpty { continuation.yield(rest) }
            continuation.finish()
        }
        Self.readThread(name: "Runners.stderr.\(process.pid)", handle: stderr) { chunk in
            self.stderrTail.withLock { state in
                state.data.append(chunk)
                if state.data.count > Self.stderrLimit { state.data = Data(state.data.suffix(Self.stderrLimit)) }
            }
        } onEOF: {
            let waiters = self.stderrTail.withLock { state in
                state.finished = true
                defer { state.waiters = [] }
                return state.waiters
            }
            for waiter in waiters { waiter.resume() }
        }
    }

    func write(_ line: String) async throws {
        guard let stdin else { throw POSIXError(.EBADF) }
        let data = Data((line + "\n").utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writeQueue.async {
                do { try stdin.write(contentsOf: data); continuation.resume() } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func closeInput() async {
        guard let stdin else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async {
                try? stdin.close()
                continuation.resume()
            }
        }
    }

    func waitForExit() async -> HeadlessExit {
        let status = await process.waitForExit()
        // stderr reaches EOF once every writer is gone; don't wait long for grandchildren holding it.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.stderrFinished() }
            group.addTask { try? await Task.sleep(for: .milliseconds(500)) }
            await group.next()
            group.cancelAll()
        }
        let text = stderrTail.withLock { String(decoding: $0.data, as: UTF8.self) }
        return HeadlessExit(status: status, stderr: text)
    }

    func terminate() async {
        await supervisor.stop(process.entry.session)
        _ = await process.waitForExit()
    }

    private func stderrFinished() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = stderrTail.withLock { state -> Bool in
                if state.finished { return true }
                state.waiters.append(continuation)
                return false
            }
            if done { continuation.resume() }
        }
    }

    /// Blocking reads on a dedicated thread until EOF.
    private static func readThread(name: String, handle: FileHandle,
                                   onData: @escaping @Sendable (Data) -> Void,
                                   onEOF: @escaping @Sendable () -> Void) {
        let fd = handle.fileDescriptor
        let thread = Thread {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                onData(Data(buffer[0..<n]))
            }
            withExtendedLifetime(handle) {} // the FileHandle owns the fd; keep it open while reading
            onEOF()
        }
        thread.name = name
        thread.stackSize = 256 * 1024
        thread.start()
    }
}
