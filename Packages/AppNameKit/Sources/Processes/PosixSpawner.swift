import Darwin
import Foundation

/// The spawn wrapper: `posix_spawn` with `POSIX_SPAWN_SETPGROUP` (pgid 0, so the child leads its own
/// process group), `POSIX_SPAWN_CLOEXEC_DEFAULT` (the child inherits only its three standard streams),
/// default signal dispositions and an empty signal mask.
public struct PosixSpawner: ProcessSpawning {
    public init() {}

    public func spawn(_ request: SpawnRequest) throws -> SpawnedProcess {
        switch request.io {
        case .pipes(let stdinMode):
            return try spawnWithPipes(request, stdin: stdinMode)
        }
    }

    private func spawnWithPipes(_ request: SpawnRequest, stdin stdinMode: StandardInput) throws -> SpawnedProcess {
        var opened: [Int32] = []
        func makePipe() throws -> (read: Int32, write: Int32) {
            var fds: [Int32] = [0, 0]
            guard pipe(&fds) == 0 else { throw SpawnError(operation: "pipe", code: errno) }
            opened += fds
            return (fds[0], fds[1])
        }
        var keepOpen: Set<Int32> = []
        defer { for fd in opened where !keepOpen.contains(fd) { close(fd) } }

        let stdinPipe = stdinMode == .pipe ? try makePipe() : nil
        let stdoutPipe = try makePipe()
        let stderrPipe = try makePipe()

        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let stdinPipe {
            posix_spawn_file_actions_adddup2(&actions, stdinPipe.read, STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe.write, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe.write, STDERR_FILENO)
        posix_spawn_file_actions_addchdir(&actions, request.workingDirectory.path)

        let pid = try posixSpawn(request, actions: &actions)

        // Parent ends. CLOEXEC so other spawns in this app (not using CLOEXEC_DEFAULT) don't inherit them.
        let parentEnds = [stdinPipe?.write, stdoutPipe.read, stderrPipe.read].compactMap { $0 }
        for fd in parentEnds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC); keepOpen.insert(fd) }
        let io = ProcessIO.pipes(
            stdin: stdinPipe.map { FileHandle(fileDescriptor: $0.write, closeOnDealloc: true) },
            stdout: FileHandle(fileDescriptor: stdoutPipe.read, closeOnDealloc: true),
            stderr: FileHandle(fileDescriptor: stderrPipe.read, closeOnDealloc: true))
        return started(pid: pid, request: request, io: io)
    }

    private func posixSpawn(_ request: SpawnRequest,
                            actions: inout posix_spawn_file_actions_t?) throws -> pid_t {
        var attr = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(flags))
        posix_spawnattr_setpgroup(&attr, 0)
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attr, &mask)

        let argv = [request.executable.path] + request.arguments
        let env = SpawnEnvironment.child(of: request.environment, session: request.session)
            .map { "\($0.key)=\($0.value)" }
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup($0) } + [nil]
        defer { (cArgv + cEnv).forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, request.executable.path, &actions, &attr, cArgv, cEnv)
        guard rc == 0 else { throw SpawnError(operation: "posix_spawn", code: rc) }
        return pid
    }

    /// Records the start time (readable even if the child already exited: it stays a zombie until the
    /// waitpid thread reaps it) and starts exit observation.
    private func started(pid: pid_t, request: SpawnRequest, io: ProcessIO) -> SpawnedProcess {
        let startTime = ProcessTable.info(pid: pid)?.startTime ?? Date()
        let entry = LedgerEntry(session: request.session, pgid: pid, pid: pid, startTime: startTime)
        let process = SpawnedProcess(entry: entry, io: io)
        process.observeExit()
        return process
    }
}
