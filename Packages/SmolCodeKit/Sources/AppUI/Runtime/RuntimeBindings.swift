import AppCore
import Foundation
import Runners

/// What a Session's turns, goal, commands and process set off in other features. All of it is written out here, in the order it happens.
@MainActor
final class RuntimeBindings {
    struct Needs {
        /// Notes the branch checked out in the Session's folder, for a harness that doesn't record it.
        var noteBranch: @MainActor (SessionID) -> Void
        var connectorPlace: @MainActor (SessionID) -> ConnectorPlace?
    }

    private let harnesses: HarnessRegistry
    private let pullRequests: PullRequestsModel
    private let nestedWork: NestedSessionCoordinator
    private let goalWork: GoalCoordinator
    private let usage: UsageStore
    private let commandNotes: CommandNotesStore
    private let connectors: ConnectorStore
    private let remoteControl: RemoteControlCoordinator
    private let needs: Needs

    init(harnesses: HarnessRegistry, pullRequests: PullRequestsModel, nestedWork: NestedSessionCoordinator, goalWork: GoalCoordinator, usage: UsageStore,
         commandNotes: CommandNotesStore, connectors: ConnectorStore, remoteControl: RemoteControlCoordinator, needs: Needs) {
        self.harnesses = harnesses
        self.pullRequests = pullRequests
        self.nestedWork = nestedWork
        self.goalWork = goalWork
        self.usage = usage
        self.commandNotes = commandNotes
        self.connectors = connectors
        self.remoteControl = remoteControl
        self.needs = needs
    }

    /// Before each start.
    func follow(_ rt: SessionRuntime) {
        let id = rt.sessionID, driver = harnesses.driver(of: id)
        rt.onResult = { [weak self] result in
            driver.turnEnded(id, result)
            guard let self else { return }
            // Before its pull requests are looked for: they're found by the branch (ADR 0217).
            if !driver.features.contains(.recordsBranch) { needs.noteBranch(id) }
            if driver.connectors != nil { Task { [weak self] in if let self, let place = needs.connectorPlace(id) { await connectors.turnEnded(at: place) } } }
            pullRequests.turnEnded(id)
            nestedWork.turnEnded(id, result)
            Task { [weak self] in await self?.nestedWork.settle() }
        }
        rt.onSettled = { [weak self] exited in
            if exited { self?.nestedWork.processEnded(id); self?.usage.stopWaiting(for: id) }
            Task { await self?.nestedWork.settle() }
            Task { await self?.goalWork.startWaiting(id) }
        }
        rt.onGoal = { [weak self] in self?.goalWork.changed($0, in: id) }
        rt.onState = { [weak self] in self?.goalWork.runClock(id, $0 == .running) }
        rt.onCommandStopped = { [weak self] in self?.commandNotes.note(command: $0, stopped: $1, in: id) }
        // Its harness tells the agent little (codex-facts), and nothing of a command the user stopped: it hears it with the next message, or
        // at once while it works towards a goal (ADR 0230).
        rt.onCommandEnded = { [weak self] command, end in
            self?.commandNotes.add([CommandNotes.line(command, end)], for: id)
            Task { await self?.goalWork.tellOfCommands(id) }
            // Its Session may have been all that kept a nested one waiting for a slot.
            Task { await self?.nestedWork.settle() }
        }
    }

    /// Remote Control lasts as long as the process: a restart (rewind, MCP change, back from the terminal, a crash) turns it back on.
    func started(_ rt: SessionRuntime) async {
        let id = rt.sessionID
        await remoteControl.processStarted(rt)
        guard harnesses.driver(of: id).connectors != nil else { return }
        Task { [weak self] in
            guard let self, let place = needs.connectorPlace(id) else { return }
            await connectors.processStarted(at: place)
        }
    }
}
