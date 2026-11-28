import Foundation

/// A shell command the user ran from the composer (`!cmd`, ADR 0068), or with the TUI's shell mode, and
/// its output.
public struct ShellRun: Sendable, Equatable {
    public var command: String
    public var stdout: String
    public var stderr: String
    /// nil when unknown (the TUI doesn't record it) or the command was stopped.
    public var exitCode: Int32?

    public init(command: String, stdout: String = "", stderr: String = "", exitCode: Int32? = nil) {
        self.command = command
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }

    public var failed: Bool { (exitCode ?? 0) != 0 }
}

/// The text form of shell runs, the same tags the TUI writes into the JSONL (cli-facts.md, "Shell mode"):
/// `<bash-input>cmd</bash-input><bash-stdout>…</bash-stdout><bash-stderr>…</bash-stderr>`, plus
/// `<bash-exit-code>` (as the CLI's `bash_command` reply has) when the command failed. The app puts them in
/// front of the next prompt, so the model sees them the way it sees the TUI's.
public enum ShellBlocks {
    /// Output kept per stream for the model: the CLI's own default for Bash output (`BASH_MAX_OUTPUT_LENGTH`).
    public static let contextLimit = 30_000

    public static func format(_ runs: [ShellRun]) -> String {
        runs.map { run in
            var s = "<bash-input>\(run.command)</bash-input>\n"
            s += "<bash-stdout>\(clip(run.stdout))</bash-stdout><bash-stderr>\(clip(run.stderr))</bash-stderr>"
            if let code = run.exitCode, code != 0 { s += "<bash-exit-code>\(code)</bash-exit-code>" }
            return s
        }.joined(separator: "\n")
    }

    /// The prompt sent to the model: the runs, then the user's text.
    public static func prompt(_ text: String, after runs: [ShellRun]) -> String {
        guard !runs.isEmpty else { return text }
        let blocks = format(runs)
        return text.isEmpty ? blocks : blocks + "\n\n" + text
    }

    /// Splits text into the shell runs at its start and the rest. A `<bash-input>` without output (the TUI's
    /// first line) is a run with empty output; output without input (the TUI's second line) is a run with an
    /// empty command.
    public static func split(_ text: String) -> (runs: [ShellRun], rest: String) {
        var runs: [ShellRun] = []
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0.isWhitespace }
            if rest.hasPrefix("<bash-input>"), let input = take("bash-input", from: &rest) {
                runs.append(ShellRun(command: unescape(input)))
            } else if rest.hasPrefix("<bash-stdout>") || rest.hasPrefix("<bash-stderr>") {
                var run = runs.last.flatMap { $0.stdout.isEmpty && $0.stderr.isEmpty && $0.exitCode == nil ? $0 : nil }
                    ?? ShellRun(command: "")
                let isNew = runs.last.map { $0 != run } ?? true
                if let out = take("bash-stdout", from: &rest) { run.stdout = out }
                rest = rest.drop { $0.isWhitespace }
                if let err = take("bash-stderr", from: &rest) { run.stderr = err }
                if let code = take("bash-exit-code", from: &rest) { run.exitCode = Int32(code.trimmingCharacters(in: .whitespaces)) }
                if isNew { runs.append(run) } else { runs[runs.count - 1] = run }
            } else {
                break
            }
        }
        return (runs, String(rest))
    }

    /// True when the text is only shell blocks (a TUI shell line, or a message the app sent with no prompt).
    public static func isOnlyShell(_ text: String) -> Bool {
        let (runs, rest) = split(text)
        return !runs.isEmpty && rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Keeps the start and the end of long output, with a note of what was cut in between.
    public static func clip(_ s: String, limit: Int = contextLimit) -> String {
        guard s.count > limit else { return s }
        let head = s.prefix(limit * 2 / 3), tail = s.suffix(limit / 3)
        return "\(head)\n… [\(s.count - head.count - tail.count) characters cut] …\n\(tail)"
    }

    /// Removes terminal escape sequences (colors, cursor moves) and carriage-return overwrites.
    public static func stripANSI(_ s: String) -> String {
        var out = s.replacing(/\u{1B}\[[0-9;?]*[ -\/]*[@-~]/, with: "")
        out = out.replacing(/\u{1B}\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)/, with: "")
        out = out.replacing(/\u{1B}[@-Z\\-_]/, with: "")
        // A progress bar redraws its line with \r: keep only what the line ended as.
        if out.contains("\r") {
            out = out.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                let line = line.hasSuffix("\r") ? line.dropLast() : line
                return String(line.split(separator: "\r", omittingEmptySubsequences: false).last ?? "")
            }.joined(separator: "\n")
        }
        return out
    }

    private static func take(_ tag: String, from rest: inout Substring) -> String? {
        let open = "<\(tag)>", close = "</\(tag)>"
        guard rest.hasPrefix(open), let end = rest.range(of: close) else { return nil }
        let body = rest[rest.index(rest.startIndex, offsetBy: open.count)..<end.lowerBound]
        rest = rest[end.upperBound...]
        return String(body)
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
