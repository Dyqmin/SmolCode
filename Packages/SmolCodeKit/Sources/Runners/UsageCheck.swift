import AppCore
import Foundation
import Processes

/// Reads the plan's limits on request: a one-off `claude -p /usage`. The CLI answers it locally (a
/// `<synthetic>` message, no API call, cost 0; cli-facts) and nothing is saved as a Session
/// (`--no-session-persistence`). Spawned through the supervisor, so it has the Marker and a Ledger entry.
public enum UsageCheck {
    public enum Failure: Error, Equatable { case noAnswer(stderr: String), timedOut }

    public static let arguments = ["-p", "/usage", "--output-format", "stream-json", "--verbose", "--no-session-persistence"]

    /// The `/usage` text. `cwd` is a fixed folder of the app's (the CLI still makes an empty project folder
    /// for it under the Account's `projects`; one folder, reused).
    public static func run(supervisor: ProcessSupervisor, executable: URL, cwd: URL,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           accountEnvironment: [String: String] = [:],
                           timeout: Duration = .seconds(30)) async throws -> String {
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let request = SpawnRequest(executable: executable, arguments: arguments, environment: environment,
                                   addedEnvironment: accountEnvironment,
                                   workingDirectory: cwd, session: SessionID(UUID().uuidString.lowercased()),
                                   io: .pipes(stdin: .nullDevice))
        let process = try await supervisor.start(request)
        let connection = ProcessHeadlessConnection(process: process, supervisor: supervisor)
        let started = ContinuousClock.now
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await connection.terminate()
        }
        defer { watchdog.cancel() }
        var text: String?
        for await line in connection.stdoutLines {
            guard let data = line.data(using: .utf8), let json = try? JSONDecoder().decode(JSONValue.self, from: data),
                  json["type"]?.stringValue == "assistant", json["message"]?["model"]?.stringValue == "<synthetic>",
                  case .array(let blocks)? = json["message"]?["content"] else { continue }
            text = blocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }
        let exit = await connection.waitForExit()
        if let text { return text }
        if ContinuousClock.now - started >= timeout { throw Failure.timedOut }
        throw Failure.noAnswer(stderr: exit.stderr)
    }
}
