import AppCore
import Foundation
import Runners

/// The CLI's own breakdown (`get_context_usage`), of this app's process of the Session.
extension ClaudeDriver: HarnessContextReport {
    func contextReport(from runtime: SessionRuntime) async throws -> ContextReport {
        guard let runner = runtime.claude else { throw HarnessRefusal(reason: "its process isn’t Claude Code’s") }
        return ContextReport(claude: try await runner.contextUsage())
    }
}

extension ContextReport {
    init(claude reply: JSONValue) {
        func int(_ key: String) -> Int { Int(reply[key]?.doubleValue ?? 0) }
        let categories = (reply["categories"]?.arrayValue ?? []).compactMap { c -> Category? in
            guard let name = c["name"]?.stringValue, let tokens = c["tokens"]?.doubleValue else { return nil }
            let kind: Category.Kind = switch c["kind"]?.stringValue {
            case "free": .free
            case "buffer": .buffer
            case "deferred": .deferred
            default: .used
            }
            return Category(id: c["id"]?.stringValue ?? name, name: name, tokens: Int(tokens), kind: kind)
        }
        let compacts = reply["isAutoCompactEnabled"]?.boolValue == true
        self.init(model: reply["model"]?.stringValue, total: int("totalTokens"), window: int("maxTokens"), percentage: int("percentage"),
                  categories: categories, autoCompactsAt: compacts ? reply["autoCompactThreshold"]?.doubleValue.map { Int($0) } : nil,
                  note: "From Claude Code's own count for this app's process of the Session. Another app (the desktop app, a terminal) loads other tools and MCP servers, so its split differs; the total is the same conversation.")
    }
}

/// Over the control channel (cli-facts, "Remote Control").
extension ClaudeDriver: HarnessRemoteControl {
    func setRemoteControl(_ on: Bool, in runtime: SessionRuntime) async throws -> URL? {
        guard let runner = runtime.claude else { throw HarnessRefusal(reason: "its process isn’t Claude Code’s") }
        return try await runner.setRemoteControl(on)?.sessionURL
    }
}

/// `claude` itself, in the embedded terminal.
extension ClaudeDriver: HarnessTerminal {
    func makeTerminal(for id: SessionID, services: RunnerServices, attention: TerminalAttentionCenter) throws -> EmbeddedTerminalRunner {
        if let terminalLauncher { return EmbeddedTerminalRunner(launcher: terminalLauncher, lock: services.locks, attentionCenter: attention) }
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        return EmbeddedTerminalRunner(
            launcher: SupervisedTerminalLauncher(supervisor: services.supervisor, executable: executable,
                                                 environment: services.environment.values, accountEnvironment: context.account(of: id).config.environment),
            lock: services.locks, attentionCenter: attention)
    }

    /// The headless ones plus the documented TUI flag. The TUI has no control channel to carry App tools (ADR 0142).
    func terminalArguments(for id: SessionID, remoteControl: Bool) -> [String] {
        launchArguments(for: id, terminal: true) + (remoteControl ? ["--remote-control"] : [])
    }
}

/// Its file checkpoints: a one-off `claude --rewind-files` (`FileRewind`).
extension ClaudeDriver: HarnessFileRestore {
    func canRestoreFiles(to prompt: String, in transcript: URL) async -> Bool {
        await Task.detached { FileRewind.hasCheckpoint(transcript: transcript, promptUUID: prompt) }.value
    }

    func restoreFiles(of id: SessionID, to prompt: String, in folder: URL, services: RunnerServices) async throws {
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        do {
            try await FileRewind.run(session: id, promptUUID: prompt, cwd: folder, supervisor: services.supervisor, executable: executable,
                                     environment: services.environment.values, accountEnvironment: context.account(of: id).config.environment)
        } catch FileRewind.Failure.refused(let message) {
            throw HarnessRefusal(reason: message)
        }
    }
}

/// `ExitPlanMode` waits for the answer in the turn.
extension ClaudeDriver: HarnessPlanMode {
    func acceptanceSummary(in id: SessionID) -> String { "Start; Claude asks before each edit" }
    func acceptanceModes(in id: SessionID) -> [SessionMode] { [.auto, .acceptEdits] }

    /// The request ends with its process, and the CLI takes no answer to it later.
    func waitingPlan(of id: SessionID) async -> ProposedPlan? { nil }

    /// Accepting leaves plan mode (the CLI switches); revising and rejecting stay in it.
    func answer(_ answer: PlanAnswer, to plan: ProposedPlan, in id: SessionID) async -> String? {
        guard let runtime = context.runtimes[id], let request = runtime.pendingRequests.first(where: { $0.requestID == plan.id }) else { return nil }
        switch answer {
        case .accept(nil):
            await runtime.respond(request, .allow(request))
            planEnded(id)
        case .accept(let mode?):
            // The mode change rides on the answer, so it lands after the CLI's own switch to `default`.
            await runtime.respond(request, .allowAndUpdate(updatedInput: request.input, permissions: [
                ["type": "setMode", "mode": .string(mode.cli), "destination": "session"],
            ]))
            planEnded(id)
        case .revise(let words):
            await runtime.respond(request, .deny(message: words.isEmpty ? "The user wants to keep planning." : words))
        case .reject:
            await runtime.respond(request, .deny(message: "The user rejected the plan."))
            await runtime.interrupt()
        }
        return nil
    }
}
