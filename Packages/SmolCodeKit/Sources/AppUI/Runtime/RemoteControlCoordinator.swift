import AppCore
import Foundation
import Observation
import Runners

/// Remote Control (ADR 0064): on for as long as the user wants it, though it lasts only as long as a process.
@MainActor @Observable
final class RemoteControlCoordinator {
    struct Needs {
        var services: @MainActor () -> RunnerServices
        /// The Session hasn't had its first prompt.
        var isDraft: @MainActor (SessionID) -> Bool
        var runsInTerminal: @MainActor (SessionID) -> Bool
        /// Shows an error.
        var show: @MainActor (String) -> Void
    }

    /// The Sessions with it on: kept across process restarts until turned off.
    private(set) var wanted: Set<SessionID> = []
    /// The pages to follow them on, as their processes said.
    private(set) var links: [SessionID: URL] = [:]

    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let needs: Needs

    init(harnesses: HarnessRegistry, processes: RuntimeCoordinator, needs: Needs) {
        self.harnesses = harnesses
        self.processes = processes
        self.needs = needs
    }

    /// Whether the Session can turn it on: its harness has it, it has a conversation (not a draft) and adapts to the
    /// Strategy's capabilities (headless has `.remoteControl`; the terminal gets `--remote-control`).
    func isAvailable(_ id: SessionID?) -> Bool {
        guard let id, !needs.isDraft(id), harnesses.driver(of: id).remoteControl != nil else { return false }
        return needs.services().executable != nil
    }

    /// Turns it on or off. On starts the Session's process if needed and keeps it alive while idle;
    /// the link appears in the Session card.
    func set(_ on: Bool, for id: SessionID) async {
        if on {
            wanted.insert(id)
            if let rt = processes[id], rt.runner.isProcessRunning {
                await enable(rt)
            } else if !needs.runsInTerminal(id) {
                do { _ = try await processes.start(id) } catch {
                    wanted.remove(id)
                    needs.show("Couldn't turn on Remote Control: \(error)")
                }
            }
            // A running terminal picks it up at its next start (`--remote-control`).
        } else {
            wanted.remove(id)
            links[id] = nil
            needs.services().pool.pinned.remove(id)
            if let rt = processes[id], rt.runner.isProcessRunning {
                do { _ = try await harnesses.driver(of: id).remoteControl?.setRemoteControl(false, in: rt) } catch {
                    needs.show("Couldn't turn off Remote Control: \(error)")
                }
            }
        }
    }

    /// A process started (after a rewind, an MCP change, the terminal, a crash): it's turned on again.
    func processStarted(_ rt: SessionRuntime) async {
        if wanted.contains(rt.sessionID) { await enable(rt) }
    }

    private func enable(_ rt: SessionRuntime) async {
        let id = rt.sessionID
        guard let part = harnesses.driver(of: id).remoteControl, rt.capabilities.contains(.remoteControl) else { return }
        do {
            let link = try await part.setRemoteControl(true, in: rt)
            guard wanted.contains(id) else { return }  // turned off meanwhile; the process was told after this
            links[id] = link
            needs.services().pool.pinned.insert(id)
        } catch {
            needs.show("Couldn't turn on Remote Control: \(error)")
        }
    }

    /// The app stopped an idle process for its own reasons: it comes back right away.
    func processStopped(_ id: SessionID) {
        guard wanted.contains(id), !needs.runsInTerminal(id) else { return }
        Task { _ = try? await processes.start(id) }
    }
}
