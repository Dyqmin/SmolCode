import AppCore
import AppKit
import Foundation
import Observation
import Processes
import ReadModel
import Runners

/// `!` commands (ADR 0068): each Session's until they go with a prompt, where its next one runs, and what was typed before.
/// Apart from `ComposerStore`: these run processes, and show at the transcript's end while they do.
@MainActor @Observable
final class ShellCommandStore {
    /// Each Session's commands, until they go with a prompt. Kept in memory only.
    private var commands: [SessionID: [ShellCommand]] = [:]
    /// Where the next command runs, when a `cd` moved it inside the Session's folder (ADR 0068).
    private var folders: [SessionID: String] = [:]
    /// Commands typed, newest last, for ↑ in shell mode (ADR 0068). In the app's defaults.
    private(set) var history: [String]

    /// Each command's work, from preparing it to its end; also of one that was dropped.
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stops: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var isClosing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let services: () -> RunnerServices?
    @ObservationIgnored private let onLongCommandEnd: () -> Void

    /// Commands running longer than this play the "finished" sound when they end in the background.
    static let longCommand: TimeInterval = 10

    /// `services` make the processes, asked for only when one is needed. `onLongCommandEnd`: a long one ended while the user was elsewhere.
    init(defaults: UserDefaults, services: @escaping () -> RunnerServices?, onLongCommandEnd: @escaping () -> Void) {
        self.defaults = defaults
        self.services = services
        self.onLongCommandEnd = onLongCommandEnd
        history = defaults.stringArray(forKey: "shellHistory") ?? []
    }

    subscript(_ id: UUID) -> ShellCommand? { commands.values.lazy.flatMap { $0 }.first { $0.id == id } }

    func commands(of id: SessionID?) -> [ShellCommand] { id.flatMap { commands[$0] } ?? [] }

    /// The Session's commands that will go with its next prompt.
    func attached(to id: SessionID?) -> [ShellCommand] { commands(of: id).filter(\.isAttachable) }

    /// Where the Session's next command runs: where the last `cd` left it, inside `root`, its folder (ADR 0068).
    func workingFolder(of id: SessionID, in root: String) -> String {
        if let cwd = folders[id], ShellPaths.isInside(cwd, (root as NSString).resolvingSymlinksInPath),
           FileManager.default.fileExists(atPath: cwd) { return cwd }
        return root
    }

    // MARK: Running

    /// Runs a command typed for the Session, whose folder is `root` (ADR 0068). Spawns only the shell, never an agent.
    func run(_ command: String, for id: SessionID, in root: String?) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        remember(command)
        start(command, session: id, root: root, replacing: nil)
    }

    /// Runs a command again where its Session's shell is now; it takes the old one's place (ADR 0068).
    func rerun(_ id: UUID, in root: (SessionID) -> String?) {
        guard let old = self[id], !old.isRunning, let session = commands.first(where: { $0.value.contains { $0.id == id } })?.key else { return }
        start(old.command, session: session, root: root(session), replacing: id)
    }

    /// Runs a command from an earlier message again (its card in the transcript).
    func rerun(command: String, for id: SessionID, in root: String?) {
        guard !command.isEmpty else { return }
        start(command, session: id, root: root, replacing: nil)
    }

    /// Stops a running command and everything it started (its process group).
    func stop(_ id: UUID) {
        guard let shell = self[id], shell.isRunning, let pid = shell.processID else { return }
        shell.stopWanted = true
        guard shell.hasSpawned else {
            shell.endedAt = Date()
            shell.state = .notRun("Stopped before it started.")
            return
        }
        guard let supervisor = services()?.supervisor else { return }
        end(id, pid, supervisor)
    }

    private func end(_ id: UUID, _ pid: SessionID, _ supervisor: ProcessSupervisor) {
        stops[id] = Task {
            await supervisor.stop(pid)
            stops[id] = nil
        }
    }

    /// The app is quitting: stops every command and waits for its end. None starts any more.
    func stopAll() async {
        isClosing = true
        for shell in commands.values.joined() { stop(shell.id) }
        for run in Array(runs.values) { await run.value }
        for stop in Array(stops.values) { await stop.value }  // the supervisor clears its records last
    }

    /// Drops a command: it won't go with the next prompt (a running one is stopped).
    func remove(_ id: UUID) {
        stop(id)
        for (session, list) in commands { commands[session] = list.filter { $0.id != id } }
    }

    /// The prompt with the finished commands in front; they leave the pending list (running ones stay for the
    /// next prompt; ones that didn't run are dropped).
    func take(into prompt: String, for id: SessionID) -> String {
        guard let list = commands[id], !list.isEmpty else { return prompt }
        let attached = list.filter(\.isAttachable)
        commands[id] = list.filter(\.isRunning)
        return ShellBlocks.prompt(prompt, after: attached.map(\.run))
    }

    private func start(_ command: String, session id: SessionID, root: String?, replacing: UUID?) {
        let folder = root.map { workingFolder(of: id, in: $0) }
        let shell = ShellCommand(command: command, folder: folder ?? "",
                                 root: root.map { ($0 as NSString).resolvingSymlinksInPath } ?? "")
        var list = commands[id] ?? []
        if let replacing, let i = list.firstIndex(where: { $0.id == replacing }) { list[i] = shell } else { list.append(shell) }
        commands[id] = list
        if let why = ShellCommandRunner.needsTerminal(command) { shell.state = .notRun(why); return }
        guard let folder, let root else { shell.state = .notRun("Choose a folder for this Session first."); return }
        let processID = ShellCommandRunner.processID()
        shell.processID = processID
        let pwdFile = FileManager.default.temporaryDirectory.appending(path: "shell-pwd-\(processID.rawValue)")
        guard !isClosing else { shell.state = .notRun("The app is closing."); return }
        runs[shell.id] = Task {
            defer { runs[shell.id] = nil }
            do {
                guard let services = await services()?.ready() else { shell.state = .notRun("The app is closing."); return }
                guard shell.isRunning else { return }  // stopped meanwhile
                shell.hasSpawned = true
                let events = try await ShellCommandRunner.start(command, cwd: URL(fileURLWithPath: folder), id: processID,
                                                                supervisor: services.supervisor,
                                                                environment: services.environment.values,
                                                                loginShell: LoginShellEnvironment.needsShellPATH(services.environment.values), pwdFile: pwdFile)
                // Stopped while it was being spawned: the supervisor didn't have it yet.
                if shell.stopWanted { end(shell.id, processID, services.supervisor) }
                for await event in events {
                    switch event {
                    case .stdout(let s): shell.append(s, error: false)
                    case .stderr(let s): shell.append(s, error: true)
                    case .exited(let status):
                        shell.endedAt = Date()
                        if case .exited(let code) = status { shell.state = .finished(exitCode: code) }
                        else { shell.state = .finished(exitCode: nil) }
                    }
                }
                if shell.isRunning { shell.endedAt = Date(); shell.state = .finished(exitCode: nil) }
            } catch {
                shell.state = .notRun("Couldn't start the shell: \(error)")
                return
            }
            follow(id, after: pwdFile, root: root, command: shell)
            // A long command finishing while you're elsewhere plays the "finished" sound, if one is chosen.
            if (shell.duration ?? 0) >= Self.longCommand, NSApp?.isActive != true, Bundle.main.bundleIdentifier != nil {
                onLongCommandEnd()
            }
        }
    }

    /// Follows a `cd`: the next command starts where this one ended, unless that's outside the Session's
    /// folder (then it starts in the folder again, and the card says so).
    private func follow(_ id: SessionID, after pwdFile: URL, root: String, command: ShellCommand) {
        defer { try? FileManager.default.removeItem(at: pwdFile) }
        guard let ended = try? String(contentsOf: pwdFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !ended.isEmpty,
              // One that stayed where it began says nothing: another command's `cd` may have come in between.
              !ShellPaths.isSame(ended, (command.folder as NSString).resolvingSymlinksInPath) else { return }
        let realRoot = (root as NSString).resolvingSymlinksInPath
        if ShellPaths.isInside(ended, realRoot) {
            folders[id] = ended == realRoot ? nil : ended
        } else {
            folders[id] = nil
            command.note = "That left the Session's folder; the next command starts in \(URL(fileURLWithPath: root).lastPathComponent) again."
        }
    }

    private func remember(_ command: String) {
        history.removeAll { $0 == command }
        history.append(command)
        if history.count > 200 { history.removeFirst(history.count - 200) }
        defaults.set(history, forKey: "shellHistory")
    }
}
