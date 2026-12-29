import Foundation

/// A git repository (or worktree) that holds a folder. Reading the current branch reads files only; listing,
/// switching and adding worktrees run `git` once (ADR 0060).
public struct GitRepo: Sendable, Equatable {
    /// The working tree's top folder.
    public let root: URL
    /// The folder `HEAD` lives in: `<root>/.git`, or a worktree's own folder under the main repo's `.git`.
    let gitDir: URL

    /// The repository holding `folder`, found by walking up to a `.git` folder or file. Nil outside git.
    public static func find(containing folder: URL) -> GitRepo? {
        var dir = folder.standardizedFileURL
        let fm = FileManager.default
        while true {
            let dotGit = dir.appending(path: ".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                if isDir.boolValue { return GitRepo(root: dir, gitDir: dotGit) }
                // A worktree or submodule: `.git` is a file with `gitdir: <path>`.
                if let text = try? String(contentsOf: dotGit, encoding: .utf8),
                   let line = text.split(separator: "\n").first, line.hasPrefix("gitdir: ") {
                    let path = String(line.dropFirst("gitdir: ".count))
                    let gitDir = path.hasPrefix("/") ? URL(fileURLWithPath: path) : dir.appending(path: path)
                    return GitRepo(root: dir, gitDir: gitDir.standardizedFileURL)
                }
                return nil
            }
            if dir.pathComponents.count <= 1 { return nil }  // `/`: its parent is `/..`, not itself
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
    }

    /// The checked-out branch, read from `HEAD`. Nil when detached.
    public var currentBranch: String? {
        guard let head = try? String(contentsOf: gitDir.appending(path: "HEAD"), encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ref: refs/heads/") else { return nil }
        return String(line.dropFirst("ref: refs/heads/".count))
    }

    /// The commit that's checked out without a branch. Nil on a branch.
    public var head: String? {
        guard let head = try? String(contentsOf: gitDir.appending(path: "HEAD"), encoding: .utf8), !head.hasPrefix("ref: ") else { return nil }
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Local branches, most recently committed first.
    public func branches() async throws -> [String] {
        try await git("for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads")
            .split(separator: "\n").map(String.init)
    }

    /// Whether `name` is a commit: its hash, or a branch, a tag or another ref that leads to one.
    public func hasCommit(_ name: String) async -> Bool {
        (try? await git("rev-parse", "--verify", "--quiet", "--end-of-options", name + "^{commit}")) != nil
    }

    /// Whether tracked files have changes (staged or not). Untracked files don't count: a switch keeps them.
    public func hasTrackedChanges() async throws -> Bool {
        try await !git("status", "--porcelain", "--untracked-files=no").isEmpty
    }

    /// `git switch <branch>`.
    public func switchBranch(_ branch: String) async throws {
        _ = try await git("switch", "--no-guess", branch)
    }

    /// `git switch -c <branch> <base>`: a new branch that follows no remote one.
    public func createBranch(_ branch: String, from base: String) async throws {
        _ = try await git("switch", "--no-track", "-c", branch, base)
    }

    /// The branch new ones start from: `origin`'s default if it's among `branches`, else `main` or `master`, else the
    /// checked-out one. Reads files only.
    public func defaultBranch(among branches: [String]) -> String? {
        let file = commonDir.appending(path: "refs/remotes/origin/HEAD"), prefix = "ref: refs/remotes/origin/"
        let line = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let remote = line.hasPrefix(prefix) ? [String(line.dropFirst(prefix.count))] : []
        return (remote + ["main", "master"]).first(where: branches.contains) ?? currentBranch
    }

    /// What was typed as a branch name git accepts (`git check-ref-format --branch`), spaces as dashes. Nil when it can't be one.
    public static func branchName(from text: String) -> String? {
        let name = text.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        guard !name.isEmpty, name != "@", name != "HEAD", !name.hasPrefix("-"), !name.hasSuffix("."),
              !name.contains(".."), !name.contains("@{"),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || "~^:?*[\\".unicodeScalars.contains($0) }),
              name.split(separator: "/", omittingEmptySubsequences: false)
                  .allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock") })
        else { return nil }
        return name
    }

    /// Checks out a commit without a branch (`git switch --detach`).
    public func detach(at commit: String) async throws {
        _ = try await git("switch", "--detach", commit)
    }

    /// Adds a worktree at `path` on a new branch `newBranch` made from `base`.
    public func addWorktree(at path: URL, newBranch: String, from base: String) async throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try await git("worktree", "add", "-b", newBranch, path.path, base)
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
        public init(message: String) { self.message = message }
    }

    /// Runs `git -C <root> <args>` and returns its standard output, trimmed. A non-zero exit throws git's error
    /// text.
    @discardableResult
    func git(_ args: String...) async throws -> String {
        try await Self.run(in: root, args).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs `git -C <folder> <args>` and returns its standard output as is (for `-z` lists, where a name may
    /// start or end with a space). A non-zero exit throws git's error text.
    static func run(in folder: URL, _ args: [String]) async throws -> String {
        String(decoding: try await runData(in: folder, args), as: UTF8.self)
    }

    /// `run(in:_:)`'s output as bytes; `input` is its standard input, `accepting` the exit codes that aren't failures.
    static func runData(in folder: URL, _ args: [String], input: Data? = nil, accepting: Set<Int32> = [0]) async throws -> Data {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"  // `status` mustn't take the index lock from an editor or another git
        return try await ShortProcess.run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", folder.path] + args, environment: env,
                                          label: "git \(args.first ?? "")", input: input, accepting: accepting)
    }

    /// The git folder the repository's worktrees share (`config`, `info/exclude`): `gitDir`, or a worktree's `commondir`.
    var commonDir: URL {
        guard let common = try? String(contentsOf: gitDir.appending(path: "commondir"), encoding: .utf8) else { return gitDir }
        let path = common.trimmingCharacters(in: .whitespacesAndNewlines)
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : gitDir.appending(path: path)).standardizedFileURL
    }

    /// The URL of a remote (`origin` by default), read from the repository's `config` (a worktree's is the main
    /// repository's, through `commondir`). No process. Nil when there's no such remote.
    public func remoteURL(_ name: String = "origin") -> String? {
        guard let config = try? String(contentsOf: commonDir.appending(path: "config"), encoding: .utf8) else { return nil }
        return Self.remoteURL(name, inConfig: config)
    }

    /// `url` of `[remote "<name>"]` in a git config's text.
    static func remoteURL(_ name: String, inConfig config: String) -> String? {
        var inSection = false
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.replacingOccurrences(of: " ", with: "")
                inSection = header == "[remote\"\(name)\"]"
                continue
            }
            guard inSection, let eq = line.firstIndex(of: "=") else { continue }
            if line[..<eq].trimmingCharacters(in: .whitespaces) == "url" {
                return line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

/// A short-lived child process (`git`, `gh`): its standard output, or its error text thrown on a non-zero exit.
enum ShortProcess {
    /// `label` names it in the error thrown when it fails without saying why ("git status").
    static func run(_ executable: URL, _ args: [String], environment: [String: String], label: String,
                    timeout: Duration? = nil, input: Data? = nil, accepting: Set<Int32> = [0]) async throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = input.map { _ in Pipe() }
        if let stdin {
            process.standardInput = stdin
            // Writing to a process that already quit fails instead of killing the app.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        // The exit arrives through the termination handler, set before `run()`: `waitUntilExit()` on a
        // background thread sometimes never returned after git had exited (it hung tests for hours).
        let exit = AsyncStream<Int32> { c in
            process.terminationHandler = { c.yield($0.terminationStatus); c.finish() }
        }
        try process.run()
        let watchdog = timeout.map { limit in
            Task.detached { try? await Task.sleep(for: limit); if process.isRunning { process.terminate() } }
        }
        defer { watchdog?.cancel() }
        if let stdin, let input {
            Task.detached {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }
        // Read both pipes while it runs: a full pipe would otherwise block it from exiting.
        async let outData = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
        async let errData = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
        let (stdout, stderr) = await (outData, errData)
        var status: Int32 = -1
        for await code in exit { status = code }
        guard accepting.contains(status) else {
            let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitRepo.Failure(message: text.isEmpty ? "\(label) exited with \(status)" : text)
        }
        return stdout
    }
}
