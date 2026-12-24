import Foundation
import Git

/// What Find in Files looks for (ADR 0118).
public struct ContentQuery: Sendable, Equatable, Hashable {
    public var text: String
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(text: String, caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.text = text
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.regex = regex
    }
}

/// One matching line of a file.
public struct ContentMatch: Sendable, Equatable, Identifiable {
    /// Relative to the searched folder.
    public var path: String
    /// 1-based.
    public var line: Int
    /// The line, or a part of it around the first match when it's long; no line break.
    public var text: String
    /// Where `text` starts in the whole line, in UTF-16 units (0 unless the line was clipped).
    public var textOffset: Int
    /// The matches, in UTF-16 units of the whole line.
    public var ranges: [Range<Int>]

    public var id: String { "\(path):\(line)" }

    public init(path: String, line: Int, text: String, textOffset: Int = 0, ranges: [Range<Int>]) {
        self.path = path
        self.line = line
        self.text = text
        self.textOffset = textOffset
        self.ranges = ranges
    }
}

/// Searches a folder's files for text with ripgrep (ADR 0118): one short `rg --json` process per query, its
/// matches streamed back in batches, stopped at `matchLimit` or when the caller stops listening. What it searches
/// follows the Files panel's tree: ignored files stay out (`.gitignore`), hidden ones are in, and files over the
/// viewer's limit are skipped.
public enum ContentSearch {
    /// At most this many matching lines; the process is stopped there.
    public static let matchLimit = 2000
    /// At most this many matching lines from one file, so one file can't fill the list.
    public static let perFileLimit = 200
    /// Lines longer than this (UTF-16 units) are kept as a part around their first match.
    public static let lineLimit = 600

    public struct Failure: Error, Equatable, Sendable, CustomStringConvertible {
        public let message: String
        public var description: String { message }
        public init(message: String) { self.message = message }
    }

    /// `rg`: `PATH`, then where Homebrew and the usual installers put it (an app started from the Dock gets a
    /// short `PATH`).
    public static func ripgrep(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.cargo/bin", "\(home)/.local/bin", "/opt/local/bin", "/usr/bin"]
        for dir in dirs where !dir.isEmpty {
            let path = (dir as NSString).appendingPathComponent("rg")
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// The arguments for `query`, run in the folder (so paths come back relative, without `./`).
    public static func arguments(_ query: ContentQuery) -> [String] {
        var args = ["--json", "--no-config", "--hidden", "--max-filesize", "\(FileContent.limit)",
                    "--max-count", "\(perFileLimit)"]
        for folder in FolderReader.skippedFolders.sorted() { args += ["--glob", "!\(folder)/"] }
        args += ["--glob", "!**/\(RepoWorktrees.folder)/"]
        args.append(query.caseSensitive ? "--case-sensitive" : "--ignore-case")
        if query.wholeWord { args.append("--word-regexp") }
        if !query.regex { args.append("--fixed-strings") }
        args += ["--regexp", query.text]
        return args
    }

    /// One line of `rg --json`: a match, or nil for anything else (begin, end, summary, what it can't read).
    public static func parse(_ line: Data) -> ContentMatch? {
        guard let event = try? JSONDecoder().decode(Event.self, from: line), event.type == "match",
              let data = event.data, let path = data.path?.string, let number = data.line_number,
              var text = data.lines?.string else { return nil }
        while text.hasSuffix("\n") || text.hasSuffix("\r") { text.removeLast() }
        let utf8 = text.utf8
        let ranges: [Range<Int>] = (data.submatches ?? []).compactMap { sub in
            let start = min(max(0, sub.start), utf8.count), end = min(max(start, sub.end), utf8.count)
            let lower = utf8.index(utf8.startIndex, offsetBy: start).utf16Offset(in: text)
            let upper = utf8.index(utf8.startIndex, offsetBy: end).utf16Offset(in: text)
            return lower < upper ? lower..<upper : nil
        }
        var match = ContentMatch(path: path, line: number, text: text, ranges: ranges)
        clip(&match)
        return match
    }

    /// Keeps a long line's part around its first match (a minified file's line can be a megabyte).
    static func clip(_ match: inout ContentMatch) {
        let units = match.text.utf16
        guard units.count > lineLimit else { return }
        let first = match.ranges.first?.lowerBound ?? 0
        let lower = max(0, min(first - lineLimit / 4, units.count - lineLimit))
        let upper = min(units.count, lower + lineLimit)
        let from = String.Index(utf16Offset: lower, in: match.text), to = String.Index(utf16Offset: upper, in: match.text)
        let part = String(match.text[from..<to])
        match.textOffset = from.utf16Offset(in: match.text)
        match.text = part
    }

    /// Runs `rg` in `folder`. Batches of matches arrive as ripgrep finds them (files in no set order); the
    /// stream ends at `matchLimit`, when ripgrep is done, or throws its error when it found nothing and failed
    /// (a bad pattern). Stopping to listen stops the process.
    public static func run(_ query: ContentQuery, in folder: URL, ripgrep: URL) -> AsyncThrowingStream<[ContentMatch], Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = ripgrep
            process.arguments = arguments(query)
            process.currentDirectoryURL = folder
            process.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            let state = RunState()

            err.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { state.appendError(data) }
            }
            out.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    state.outputEnded()
                    return
                }
                let (batch, full) = state.take(data)
                if !batch.isEmpty { continuation.yield(batch) }
                if full {
                    handle.readabilityHandler = nil
                    if process.isRunning { process.terminate() }
                    state.outputEnded()
                }
            }
            // Finishing waits for both the exit and the end of the output, whichever comes last.
            state.onDone = { status, found, error in
                if status == 2, found == 0 {
                    let message = error.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }.joined(separator: " ")
                    continuation.finish(throwing: Failure(message: message.isEmpty ? "ripgrep failed" : message))
                } else {
                    continuation.finish()
                }
            }
            process.terminationHandler = { state.exited($0.terminationStatus) }
            continuation.onTermination = { _ in
                if process.isRunning { process.terminate() }
            }
            do {
                try process.run()
            } catch {
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                continuation.finish(throwing: Failure(message: error.localizedDescription))
            }
        }
    }

    /// A run's buffers, touched from the pipes' handler queues and the termination handler.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var errors = Data()
        private var found = 0
        private var status: Int32?
        private var ended = false
        private var finished = false
        var onDone: ((Int32, Int, String) -> Void)?

        /// Splits off whole lines and parses them; `full` once `matchLimit` is reached.
        func take(_ data: Data) -> (batch: [ContentMatch], full: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard found < ContentSearch.matchLimit else { return ([], true) }
            buffer.append(data)
            var batch: [ContentMatch] = []
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                if let match = ContentSearch.parse(buffer[start..<newline]) {
                    batch.append(match)
                    found += 1
                    if found >= ContentSearch.matchLimit { break }
                }
                start = buffer.index(after: newline)
            }
            buffer.removeSubrange(buffer.startIndex..<start)
            return (batch, found >= ContentSearch.matchLimit)
        }

        func appendError(_ data: Data) {
            lock.lock()
            if errors.count < 4096 { errors.append(data) }
            lock.unlock()
        }

        func outputEnded() {
            lock.lock()
            ended = true
            finishIfDone()
        }

        func exited(_ code: Int32) {
            lock.lock()
            status = code
            finishIfDone()
        }

        /// Called holding the lock; releases it.
        private func finishIfDone() {
            guard ended, let status, !finished, let onDone else { lock.unlock(); return }
            finished = true
            let found = found, errors = String(decoding: errors, as: UTF8.self)
            lock.unlock()
            onDone(status, found, errors)
        }
    }

    private struct Event: Decodable {
        var type: String
        var data: EventData?
    }

    private struct EventData: Decodable {
        var path: Text?
        var lines: Text?
        var line_number: Int?
        var submatches: [Submatch]?
    }

    /// ripgrep's text: `text` when it's UTF-8, else base64 `bytes`.
    private struct Text: Decodable {
        var text: String?
        var bytes: String?
        var string: String? { text ?? bytes.flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) } }
    }

    private struct Submatch: Decodable {
        var start: Int
        var end: Int
    }
}
