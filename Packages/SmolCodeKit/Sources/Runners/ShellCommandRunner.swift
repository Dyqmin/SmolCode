import AppCore
import Foundation
import Processes

/// Runs a shell command the user typed after `!` in the composer (ADR 0068): the user's login shell, in the
/// Session's folder, without the model and without approval (the user typed it, as in the TUI). Spawned
/// through the supervisor under an ID of its own, so it carries the Marker, sits in the Ledger, is stopped
/// with its whole process group and is reaped after a crash.
public enum ShellCommandRunner {
    public enum Event: Sendable, Equatable {
        case stdout(String)
        case stderr(String)
        case exited(ExitStatus)
    }

    /// No TTY: input is closed, pagers print straight through, colors are asked off, git never prompts.
    public static let environment: [String: String] = [
        "PAGER": "cat", "GIT_PAGER": "cat", "MANPAGER": "cat", "TERM": "dumb", "NO_COLOR": "1",
        "CLICOLOR": "0", "GIT_TERMINAL_PROMPT": "0",
    ]

    /// The supervisor's key for one command (never a real Session ID).
    public static func processID() -> SessionID { SessionID("shell-" + UUID().uuidString.lowercased()) }

    /// The user's shell (`$SHELL`, else zsh).
    public static func shell(_ environment: [String: String]) -> String { LoginShellEnvironment.shell(environment) }

    /// `-c` when `base` already has the user's PATH (read from their shell, or the app was started from one; ADR
    /// 0171): a login shell would run macOS's `path_helper` again, which puts `/usr/bin` ahead of nvm and
    /// Homebrew. `-l -c` only with launchd's bare PATH (reading the shell's failed), for `.zprofile`.
    public static func arguments(_ script: String, loginShell: Bool) -> [String] {
        loginShell ? ["-l", "-c", script] : ["-c", script]
    }

    /// The command followed by a line that writes the directory the shell ended in to `pwdFile`, keeping the
    /// command's exit status (ADR 0070: `cd` sticks for the next command). nil for shells whose syntax isn't
    /// known: the command then runs as typed and the directory doesn't carry over.
    public static func tracking(_ command: String, shell: String, pwdFile: URL) -> String? {
        let file = "'" + pwdFile.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        switch (shell as NSString).lastPathComponent {
        case "zsh", "bash", "sh", "dash", "ksh":
            return command + "\n__shell_status=$?; pwd -P > \(file) 2>/dev/null; exit $__shell_status"
        case "fish":
            return command + "\nset __shell_status $status; pwd -P > \(file) 2>/dev/null; exit $__shell_status"
        default:
            return nil
        }
    }

    public static func request(_ command: String, cwd: URL, id: SessionID,
                               environment base: [String: String] = ProcessInfo.processInfo.environment,
                               loginShell: Bool = true, pwdFile: URL? = nil) -> SpawnRequest {
        let shell = shell(base)
        let script = pwdFile.flatMap { tracking(command, shell: shell, pwdFile: $0) } ?? command
        return SpawnRequest(executable: URL(fileURLWithPath: shell), arguments: arguments(script, loginShell: loginShell),
                            environment: base, addedEnvironment: environment, workingDirectory: cwd,
                            session: id, io: .pipes(stdin: .nullDevice))
    }

    /// Why a command can't run here, or nil. Full-screen and prompting programs need a terminal; with input
    /// closed they'd fail or hang.
    public static func needsTerminal(_ command: String) -> String? {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let program = words.first(where: { !$0.contains("=") }).map({ ($0 as NSString).lastPathComponent }) else { return nil }
        if interactive.contains(program) { return "\(program) needs a terminal: run it in Terminal." }
        if program == "sudo" { return "sudo asks for a password, which needs a terminal." }
        return nil
    }

    static let interactive: Set<String> = [
        "vim", "vi", "nvim", "nano", "emacs", "pico", "less", "more", "most", "man", "top", "htop", "btop",
        "ssh", "mosh", "tmux", "screen", "watch", "fzf", "tig", "lazygit", "mc", "ranger", "claude",
    ]

    /// Starts the command; events arrive in order and end with `.exited`.
    /// With `pwdFile`, the directory the shell ends in is written there (see `tracking`).
    public static func start(_ command: String, cwd: URL, id: SessionID, supervisor: ProcessSupervisor,
                             environment: [String: String] = ProcessInfo.processInfo.environment,
                             loginShell: Bool = true, pwdFile: URL? = nil) async throws -> AsyncStream<Event> {
        let process = try await supervisor.start(request(command, cwd: cwd, id: id, environment: environment,
                                                         loginShell: loginShell, pwdFile: pwdFile))
        guard case .pipes(_, let out, let err) = process.io else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            Task.detached {
                async let a: Void = pump(out) { continuation.yield(.stdout($0)) }
                async let b: Void = pump(err) { continuation.yield(.stderr($0)) }
                _ = await (a, b)
                continuation.yield(.exited(await process.waitForExit()))
                continuation.finish()
            }
        }
    }

    /// Reads a pipe to its end, yielding text as it comes; a UTF-8 sequence split between reads waits for its rest.
    private static func pump(_ handle: FileHandle, _ yield: @Sendable @escaping (String) -> Void) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                var decoder = UTF8Chunks()
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    if let text = decoder.append(data) { yield(text) }
                }
                if let rest = decoder.flush() { yield(rest) }
                done.resume()
            }
            thread.name = "ShellCommandRunner.pump"
            thread.start()
        }
    }
}

/// Decodes UTF-8 arriving in chunks without splitting a character between them.
struct UTF8Chunks {
    private var pending = Data()

    mutating func append(_ data: Data) -> String? {
        pending.append(data)
        let cut = Self.completePrefix(pending)
        guard cut > 0 else { return nil }
        let text = String(decoding: pending.prefix(cut), as: UTF8.self)
        pending = Data(pending.dropFirst(cut))
        return text
    }

    mutating func flush() -> String? {
        defer { pending = Data() }
        return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
    }

    /// The length of `data` up to the start of a trailing incomplete sequence.
    static func completePrefix(_ data: Data) -> Int {
        let bytes = [UInt8](data.suffix(4))
        let base = data.count - bytes.count
        for back in 1...min(3, bytes.count) {
            let b = bytes[bytes.count - back]
            if b & 0b1100_0000 == 0b1000_0000 { continue }  // continuation byte: keep looking for the lead
            let needed = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            return needed > back ? base + bytes.count - back : data.count
        }
        return data.count
    }
}
