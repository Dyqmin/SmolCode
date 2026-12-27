import AppCore
import Foundation
import TestFixtures
import Testing
@testable import AppUI
import Runners

/// A message goes to the Session it was written in, wherever the user is by the time it can go out (ADR 0232).
@MainActor
struct PromptCoordinatorTests {
    @Test(.timeLimit(.minutes(1))) func planTextGoesToTheSessionItWasTypedIn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prompts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = ManyLauncher()
        model.harnesses.claude.launcher = launcher
        let id = model.startNewSession(folder: root)
        _ = try await model.processes.start(id)

        // The mode has to be changed in the running process first, which takes a moment.
        let plan = Task { await model.plans.command("Rework the parser", in: id) }
        func request() -> JSONValue? {
            for line in launcher.connection(id)?.written ?? [] {
                guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { continue }
                if json["request"]?["subtype"]?.stringValue == "set_permission_mode" { return json }
            }
            return nil
        }
        while request() == nil { try await Task.sleep(for: .milliseconds(2)) }
        let other = model.startNewSession(folder: root)
        let number = try #require(request()?["request_id"]?.stringValue)
        launcher.connection(id)?.emit(#"{"type":"control_response","response":{"subtype":"success","request_id":"\#(number)","response":{}}}"#)
        await plan.value
        #expect(launcher.prompts(id) == ["Rework the parser"] && launcher.sessions == [id] && model.drafts[other] != nil)
        await model.services.pool.shutdownAll()
    }

    /// The start fails once the user is in another Session: the prompt waits for them where it was written, and takes nothing they typed since.
    @Test(.timeLimit(.minutes(1))) func aRefusedPromptWaitsInItsSession() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prompts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root), inMemoryIndex: true, defaults: MemoryDefaults())
        let terminals = FakeTerminals()
        model.harnesses.claude.launcher = ManyLauncher()
        model.harnesses.claude.terminalLauncher = terminals
        let id = model.startNewSession(folder: root), other = model.startNewSession(folder: root)
        model.select(id)
        await model.terminals.open(id)
        model.select(other)
        #expect(await !model.prompts.send("Fix the login", to: id))
        #expect(await !model.prompts.send("And the logout", to: id))
        #expect(model.composer.prefill == nil)
        model.composer.draft.text = "Typed meanwhile"
        model.select(id)
        #expect(model.composer.prefill == "Fix the login\n\nAnd the logout\n\nTyped meanwhile")
        // Once.
        model.composer.prefill = nil
        model.select(other)
        model.select(id)
        #expect(model.composer.prefill == nil)
        // Also in the Session that's shown.
        #expect(await !model.prompts.send("Again", to: id))
        #expect(model.composer.prefill == "Again\n\nTyped meanwhile")
        await model.services.pool.shutdownAll()
    }
}
