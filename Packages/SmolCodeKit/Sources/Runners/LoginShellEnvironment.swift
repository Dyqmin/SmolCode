import AppCore
import Foundation
import Processes

/// The environment children get (ADR 0171): the app's own, with the `PATH` of the user's shell when the app was
/// opened from Finder or the Dock (launchd gives an app only `PATH=/usr/bin:/bin:/usr/sbin:/sbin`).
public struct ResolvedEnvironment: Sendable, Equatable {
    public var values: [String: String]
    /// Where it came from, for the debug view ("zsh, 1.2 s", "timed out after 10 s", …).
    public var note: String
    public var source: Source

    public enum Source: Sendable {
        /// The app's own: started from a shell, or the shell couldn't be read.
        case app
        /// The shell's `PATH` as an earlier launch read it.
        case remembered
        case shell
    }

    public init(values: [String: String], note: String, source: Source = .app) {
        self.values = values
        self.note = note
        self.source = source
    }
}

/// The last `PATH` read from the shell, kept in the app's support folder so the next launch doesn't wait for the shell.
/// Nothing else of the environment is stored.
public struct ShellPATHFile: Sendable {
    private struct Saved: Codable, Equatable {
        var shell: String
        var path: String
        /// Its folders that existed then.
        var folders: [String]
    }

    private let file: URL
    public init(directory: URL) { file = directory.appending(path: "shell-path.json") }

    /// Nil when it was read from another shell, or when one of its folders is gone: after a Node upgrade, nvm's old one is.
    public func path(of shell: String) -> String? {
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.shell == shell, !saved.path.isEmpty, saved.folders.allSatisfy(Self.exists) else { return nil }
        return saved.path
    }

    public func save(_ path: String, of shell: String) {
        let folders = path.split(separator: ":").map(String.init).filter(Self.exists)
        guard let data = try? JSONEncoder().encode(Saved(shell: shell, path: path, folders: folders)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private static func exists(_ folder: String) -> Bool { FileManager.default.fileExists(atPath: folder) }
}

/// Reads `PATH` from the user's login, interactive shell (`$SHELL -l -i -c`), at most once per launch. Only `PATH`: other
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
    private let saved: ShellPATHFile?
    private var read: Task<ResolvedEnvironment, Never>?

    public init(supervisor: ProcessSupervisor, app: [String: String] = ProcessInfo.processInfo.environment,
                saved: ShellPATHFile? = nil, timeout: Duration = LoginShellEnvironment.timeout) {
        self.supervisor = supervisor
        self.saved = saved
        self.app = app
        self.timeout = timeout
    }

    /// The `PATH` an earlier launch saved, at once, if `isUsable` (the CLI is found on it); else the shell's.
    public func environment(isUsable: @Sendable ([String: String]) -> Bool = { _ in true }) async -> ResolvedEnvironment {
        let remembered = remembered()
        if read == nil, let remembered, isUsable(remembered.values) { return remembered }
        let fresh = await readShell()
        return fresh.source == .shell ? fresh : remembered ?? fresh
    }

    /// The shell's own, whatever is saved, and saves it.
    public func readShell() async -> ResolvedEnvironment {
        if let read { return await read.value }
        let (supervisor, app, saved, timeout) = (supervisor, app, saved, timeout)
        let task = Task {
            let resolved = await Self.resolve(supervisor: supervisor, app: app, timeout: timeout)
            if resolved.source == .shell, let path = resolved.values["PATH"] { saved?.save(path, of: LoginShellEnvironment.shell(app)) }
            return resolved
        }
        read = task
        return await task.value
    }

    private func remembered() -> ResolvedEnvironment? {
        let shell = LoginShellEnvironment.shell(app)
        guard LoginShellEnvironment.needsShellPATH(app), let path = saved?.path(of: shell) else { return nil }
        return ResolvedEnvironment(values: app.merging(["PATH": path]) { $1 },
                                   note: "PATH from \((shell as NSString).lastPathComponent), as an earlier launch read it", source: .remembered)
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
        return ResolvedEnvironment(values: values, note: "PATH from \(name) in \(ms) ms", source: .shell)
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
