import AppCore
import Foundation
import Testing
@testable import Runners

/// A Codex process without a Session.
@MainActor
struct CodexHelperTests {
    /// Answers each request with what `answers` has for its method, else with an error.
    private func launcher(_ answers: [String: String]) -> CodexRunnerTests.Launcher {
        let connection = InMemoryConnection()
        Task {
            var seen = 0
            while !connection.terminated {
                let lines = connection.written
                for line in lines.dropFirst(seen) {
                    guard let j = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)), let id = j["id"]?.doubleValue,
                          let method = j["method"]?.stringValue else { continue }
                    connection.emit(answers[method].map { #"{"id":\#(Int(id)),"result":\#($0)}"# } ?? #"{"id":\#(Int(id)),"error":{"message":"no \#(method)"}}"#)
                }
                seen = lines.count
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        return CodexRunnerTests.Launcher(connection)
    }
    private let cwd = FileManager.default.temporaryDirectory.appending(path: "codex-helper-\(UUID().uuidString)")

    @Test func asksAndStops() async throws {
        let launcher = launcher(["initialize": "{}", "x/read": #"{"n":1}"#])
        #expect(try await CodexHelper.ask(launcher, "x/read", cwd: cwd) == ["n": 1])
        #expect(launcher.connection.terminated)
    }

    @Test func aRefusalIsThrownAndTheProcessStops() async throws {
        let launcher = launcher(["initialize": "{}"])
        await #expect(throws: CodexError(method: "x/read", message: "no x/read")) { try await CodexHelper.ask(launcher, "x/read", cwd: cwd) }
        #expect(launcher.connection.terminated)
    }

    @Test func notificationsComeThroughUntilItStops() async throws {
        let launcher = launcher(["initialize": "{}"])
        let helper = try await CodexHelper.start(launcher, cwd: cwd)
        launcher.connection.emit(#"{"method":"a/done","params":{"ok":true}}"#)
        var seen: [String] = []
        for await note in helper.notifications { seen.append(note.method); await helper.stop() }
        #expect(seen == ["a/done"])
        await #expect(throws: CodexError.self) { try await helper.request("late") }
    }
}
