import Darwin
import Dispatch
import Synchronization

/// The parent's end (master) of a child's pseudo-terminal (`SpawnIO.pty`).
///
/// Owns the descriptor: `write`, `resize` and `close` are safe from any thread, and the descriptor is
/// closed exactly once (by `close()`, or after the child's side hung up while reading). Closing the master
/// sends SIGHUP to the child's foreground process group. The descriptor is non-blocking and close-on-exec.
public final class PseudoTerminal: Sendable {
    private struct State {
        var fd: Int32
        var source: (any DispatchSourceRead)?
    }
    private let state: Mutex<State>

    init(fd: Int32) {
        state = Mutex(State(fd: fd, source: nil))
    }

    deinit { close() }

    public var isClosed: Bool { state.withLock { $0.fd < 0 } }

    /// The raw descriptor, or -1 once closed. Don't close it; call `close()`.
    public var fileDescriptor: Int32 { state.withLock { $0.fd } }

    /// Starts reading the child's output on a private queue. `onData` gets each chunk in order; `onEnd` is
    /// called once, after the last chunk, when the child's side hung up (every process holding the PTY
    /// exited: EOF or EIO) or `close()` was called. The descriptor is closed then. Call at most once.
    public func startReading(onData: @escaping @Sendable ([UInt8]) -> Void,
                             onEnd: @escaping @Sendable () -> Void) {
        let queue = DispatchQueue(label: "Processes.pty.read")
        state.withLock { state in
            guard state.fd >= 0, state.source == nil else {
                queue.async(execute: onEnd)
                return
            }
            let fd = state.fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    onData(Array(buffer[0..<n]))
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    self?.close() // hung up (macOS reports EIO once the slave side is gone)
                }
            }
            // The descriptor is closed only here, after the last event handler ran.
            source.setCancelHandler {
                Darwin.close(fd)
                onEnd()
            }
            state.source = source
            source.resume()
        }
    }

    /// Writes all bytes (the child's input). Waits briefly while the PTY's input queue is full. Throws
    /// `EBADF` once closed.
    public func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let result: Int = try state.withLock { state in
                guard state.fd >= 0 else { throw SpawnError(operation: "write", code: EBADF) }
                let n = bytes[offset...].withUnsafeBytes { Darwin.write(state.fd, $0.baseAddress, $0.count) }
                if n < 0, errno != EAGAIN, errno != EINTR { throw SpawnError(operation: "write", code: errno) }
                return n
            }
            if result > 0 { offset += result } else { usleep(2_000) }
        }
    }

    /// Sets the window size (`TIOCSWINSZ`); the kernel sends SIGWINCH to the child's foreground group.
    public func resize(columns: UInt16, rows: UInt16) throws {
        try state.withLock { state in
            guard state.fd >= 0 else { throw SpawnError(operation: "resize", code: EBADF) }
            var size = winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
            guard ioctl(state.fd, TIOCSWINSZ, &size) == 0 else { throw SpawnError(operation: "resize", code: errno) }
        }
    }

    /// The current window size (`TIOCGWINSZ`), or nil once closed.
    public var windowSize: (columns: UInt16, rows: UInt16)? {
        state.withLock { state in
            var size = winsize()
            guard state.fd >= 0, ioctl(state.fd, TIOCGWINSZ, &size) == 0 else { return nil }
            return (size.ws_col, size.ws_row)
        }
    }

    /// The foreground process group of the PTY (`tcgetpgrp`), or nil once closed.
    public var foregroundProcessGroup: pid_t? {
        state.withLock { state in
            guard state.fd >= 0 else { return nil }
            let pgrp = tcgetpgrp(state.fd)
            return pgrp > 0 ? pgrp : nil
        }
    }

    /// Closes the master (SIGHUP to the child's foreground group). Idempotent.
    public func close() {
        let (fd, source) = state.withLock { state in
            defer { state.fd = -1; state.source = nil }
            return (state.fd, state.source)
        }
        if let source { source.cancel() } else if fd >= 0 { Darwin.close(fd) }
    }
}
