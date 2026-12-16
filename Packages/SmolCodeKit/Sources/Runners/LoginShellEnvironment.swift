import AppCore
import Foundation
import Processes

/// The environment children get (ADR 0171): the app's own, with the `PATH` of the user's shell when the app was
/// opened from Finder or the Dock (launchd gives an app only `PATH=/usr/bin:/bin:/usr/sbin:/sbin`).
public struct ResolvedEnvironment: Sendable, Equatable {
    public var values: [String: String]
    /// Where it came from, for the debug view ("zsh, 1.2 s", "timed out after 10 s", …).
    public var note: String

    public init(values: [String: String], note: String) {
        self.values = values
        self.note = note
    }
}

/// Reads `PATH` from the user's login, interactive shell (`$SHELL -l -i -c`), once per launch. Only `PATH`: other
/// variables a `.zshrc` exports (an `ANTHROPIC_API_KEY` among them) never reach children, so nothing overrides an
/// Account behind the user's back (ADR 0109). The value is printed between two random markers, so whatever the
/// startup files print (banners, nvm notices, prompts) doesn't matter.
public enum LoginShellEnvironment {
    /// What launchd gives an app opened from Finder or the Dock.
    public static let launchdPATH = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// Startup files with nvm, oh-my-zsh or conda routinely take 1–3 s; giving up early would fail exactly the
    /// users this is for.
    public static let timeout: Duration = .seconds(10)

    /// Only an app with launchd's bare PATH reads the shell's; one started from a shell (Terminal, tests) already
    /// has the user's, possibly with overrides on purpose.
    public static func needsShellPATH(_ environment: [String: String]) -> Bool {
        (environment["PATH"] ?? "").isEmpty || environment["PATH"] == launchdPATH
    }

    /// `printenv` reads the exported variable, so a shell that keeps `PATH` as a list (fish) still gives the
    /// colon-separated form; programs by path, so no shell's own builtins are used.
    public static func script(begin: String, end: String) -> String {
        "/usr/bin/printf '%s' '\(begin)'; /usr/bin/printenv PATH; /usr/bin/printf '%s' '\(end)'"
    }

    /// The text between `begin` and `end` without `printenv`'s newline, or nil when either marker is missing or
    /// it's empty.
    public static func parse(_ output: String, begin: String, end: String) -> String? {
        guard let b = output.range(of: begin), let e = output.range(of: end, range: b.upperBound..<output.endIndex)
        else { return nil }
        let path = output[b.upperBound..<e.lowerBound].trimmingCharacters(in: .newlines)
        return path.isEmpty ? nil : path
    }

    /// The shell to read: `$SHELL`, else zsh.
    public static func shell(_ environment: [String: String]) -> String {
        environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    }
}

/// Reads the shell's `PATH` at most once; callers that ask while it's being read wait for the same read.
/// The shell is spawned through the supervisor (Marker, Ledger, own process group, stdin `/dev/null` so a
/// startup prompt can't wait for input), and its whole group is killed on timeout or once the output is in,
/// so nothing a startup file started in the background is left running.
public actor LoginShellResolver {
    private let supervisor: ProcessSupervisor
    private let app: [String: String]
    private let timeout: Duration
    private var read: Task<ResolvedEnvironment, Never>?

    public init(supervisor: ProcessSupervisor, app: [String: String] = ProcessInfo.processInfo.environment,
                timeout: Duration = LoginShellEnvironment.timeout) {
        self.supervisor = supervisor
        self.app = app
        self.timeout = timeout
    }

    public func environment() async -> ResolvedEnvironment {
        if let read { return await read.value }
        let (supervisor, app, timeout) = (supervisor, app, timeout)
        let task = Task { await Self.resolve(supervisor: supervisor, app: app, timeout: timeout) }
        read = task
        return await task.value
    }

    static func resolve(supervisor: ProcessSupervisor, app: [String: String], timeout: Duration) async -> ResolvedEnvironment {
        guard LoginShellEnvironment.needsShellPATH(app) else {
            return ResolvedEnvironment(values: app, note: "started from a shell: its PATH")
        }
        let shell = LoginShellEnvironment.shell(app)
        let name = (shell as NSString).lastPathComponent
        let token = UUID().uuidString
        let (begin, end) = ("__ENV_BEGIN_\(token)__", "__ENV_END_\(token)__")
        let id = SessionID("shell-env-" + UUID().uuidString.lowercased())
        let request = SpawnRequest(executable: URL(fileURLWithPath: shell),
                                   arguments: ["-l", "-i", "-c", LoginShellEnvironment.script(begin: begin, end: end)],
                                   environment: app, workingDirectory: FileManager.default.homeDirectoryForCurrentUser,
                                   session: id, io: .pipes(stdin: .nullDevice))
        let fallback = { (why: String) in ResolvedEnvironment(values: app, note: "\(why): the app's PATH") }
        let started = ContinuousClock.now
        let process: SpawnedProcess
        do { process = try await supervisor.start(request) } catch { return fallback("couldn't start \(name) (\(error))") }
        guard case .pipes(_, let out, let err) = process.io else { return fallback("no output from \(name)") }
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await supervisor.stop(id)
        }
        Self.drain(err)
        let data = await Self.read(out, until: Data(end.utf8))
        watchdog.cancel()
        await supervisor.stop(id)
        let elapsed = ContinuousClock.now - started
        guard let path = LoginShellEnvironment.parse(String(decoding: data, as: UTF8.self), begin: begin, end: end) else {
            return fallback(elapsed >= timeout ? "\(name) timed out after \(timeout.components.seconds) s" : "couldn't read \(name)'s PATH")
        }
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        var values = app
        values["PATH"] = path
        return ResolvedEnvironment(values: values, note: "PATH from \(name) in \(ms) ms")
    }

    /// Reads until `marker` arrives or the pipe ends; a startup file's background job may keep it open.
    private static func read(_ handle: FileHandle, until marker: Data) async -> Data {
        await withCheckedContinuation { (done: CheckedContinuation<Data, Never>) in
            let thread = Thread {
                var data = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    data.append(chunk)
                    if data.range(of: marker, in: max(0, data.count - chunk.count - marker.count)..<data.count) != nil { break }
                }
                done.resume(returning: data)
            }
            thread.name = "LoginShellResolver.read"
            thread.start()
        }
    }

    /// Reads stderr away, so a chatty startup file can't fill the pipe and block.
    private static func drain(_ handle: FileHandle) {
        let thread = Thread { while !handle.availableData.isEmpty {} }
        thread.name = "LoginShellResolver.drain"
        thread.start()
    }
}
