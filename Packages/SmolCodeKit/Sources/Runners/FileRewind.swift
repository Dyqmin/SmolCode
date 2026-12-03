import AppCore
import Foundation
import Processes

/// Restores the files a Session changed after one of its prompts: a one-off
/// `claude -p --resume <id> --rewind-files <prompt uuid>` (hidden-ish standalone flag; needs file checkpoints,
/// which `-p` saves only with `HeadlessCommand.environment`). No prompt, no model call. Spawned through the
/// supervisor, so it has the Marker and a Ledger entry (ADR 0059; cli-facts, "Rewind").
public enum FileRewind {
    public enum Failure: Error, Equatable {
        /// The CLI refused or failed (`Error: …` on stderr, non-zero exit): its message.
        case refused(String)
        case timedOut
    }

    public static func arguments(session: SessionID, promptUUID: String) -> [String] {
        ["-p", "--resume", session.rawValue, "--rewind-files", promptUUID]
    }

    public static func run(session: SessionID, promptUUID: String, cwd: URL, supervisor: ProcessSupervisor, executable: URL,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           accountEnvironment: [String: String] = [:],
                           timeout: Duration = .seconds(30)) async throws {
        let request = SpawnRequest(executable: executable, arguments: arguments(session: session, promptUUID: promptUUID),
                                   environment: environment,
                                   addedEnvironment: HeadlessCommand.environment.merging(accountEnvironment) { $1 },
                                   workingDirectory: cwd, session: session, io: .pipes(stdin: .nullDevice))
        let process = try await supervisor.start(request)
        let connection = ProcessHeadlessConnection(process: process, supervisor: supervisor)
        let started = ContinuousClock.now
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await connection.terminate()
        }
        defer { watchdog.cancel() }
        for await _ in connection.stdoutLines {}
        let exit = await connection.waitForExit()
        if exit.status == .exited(code: 0) { return }
        if ContinuousClock.now - started >= timeout { throw Failure.timedOut }
        let message = exit.stderr.split(separator: "\n").last { $0.contains("Error") }.map(String.init) ?? exit.stderr
        throw Failure.refused(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether the transcript holds a file checkpoint for this prompt (a `file-history-snapshot` line with its
    /// `messageId`). Without one the CLI refuses ("No file checkpoint found for this message.").
    public static func hasCheckpoint(transcript: URL, promptUUID: String) -> Bool {
        guard let data = try? Data(contentsOf: transcript, options: .mappedIfSafe) else { return false }
        return data.range(of: Data("\"type\":\"file-history-snapshot\",\"messageId\":\"\(promptUUID)\"".utf8)) != nil
    }
}
