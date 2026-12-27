import AppCore
import Foundation
import Layouts
import Observation
import Runners

/// The terminal Strategy (ADR 0027: the backup; switching happens between turns): the harness's TUI on a Session, in the embedded terminal,
/// in place of its headless process.
@MainActor @Observable
final class TerminalCoordinator {
    struct Needs {
        var selected: @MainActor () -> SessionID?
        var services: @MainActor () async -> RunnerServices?
        /// Ends the draft: its folder and Section are settled.
        var commitDraft: @MainActor (SessionID) -> Void
        var folder: @MainActor (SessionID) -> URL?
        /// Remote Control is on for it, so the TUI starts with it too.
        var wantsRemoteControl: @MainActor (SessionID) -> Bool
        /// The app's status line.
        var show: @MainActor (String) -> Void
    }

    /// Terminal Runners by Session. Each owns its terminal view, so scrollback survives toggling.
    private(set) var runners: [SessionID: EmbeddedTerminalRunner] = [:]
    /// The Session whose terminal is starting (the launching state).
    private(set) var launching: SessionID?
    /// Attention states of terminal Sessions, from their program status (OSC 7501, ADR 0164). Nil until first use.
    @ObservationIgnored private(set) var center: TerminalAttentionCenter?

    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let draftCheckout: DraftCheckoutCoordinator
    @ObservationIgnored private let rewinds: RewindCoordinator
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let toggles: ToggleState
    @ObservationIgnored private let motion: MotionSettings
    @ObservationIgnored private let needs: Needs

    init(harnesses: HarnessRegistry, processes: RuntimeCoordinator, draftCheckout: DraftCheckoutCoordinator, rewinds: RewindCoordinator, defaults: UserDefaults,
         toggles: ToggleState, motion: MotionSettings, needs: Needs) {
        self.harnesses = harnesses
        self.processes = processes
        self.draftCheckout = draftCheckout
        self.rewinds = rewinds
        self.defaults = defaults
        self.toggles = toggles
        self.motion = motion
        self.needs = needs
    }

    subscript(_ id: SessionID?) -> EmbeddedTerminalRunner? { id.flatMap { runners[$0] } }

    func isRunning(_ id: SessionID) -> Bool { runners[id]?.isProcessRunning == true }

    /// Terminal is the default Strategy for every Session (the billing safeguard, ADR 0027). A setting.
    var isDefault: Bool { defaults.bool(forKey: "terminalByDefault") }

    /// Whether the main surface shows it (the `mainSurface` toggle's second child).
    var isShown: Bool { toggles.selected("mainSurface") == 1 }

    /// The surface is the selected Session's.
    private func show(_ on: Bool, for id: SessionID) {
        guard needs.selected() == id else { return }
        motion.animate { toggles.select(on ? 1 : 0, in: "mainSurface") }
    }

    /// The terminal's flags, with Remote Control's while it's on.
    func launchArguments(for id: SessionID) -> [String] {
        harnesses.driver(of: id).terminal?.terminalArguments(for: id, remoteControl: needs.wantsRemoteControl(id)) ?? []
    }

    /// The Session's terminal, made if it has none.
    private func runner(for id: SessionID, _ services: RunnerServices) throws -> EmbeddedTerminalRunner {
        if let runner = runners[id] { return runner }
        guard let part = harnesses.driver(of: id).terminal else { throw HarnessRefusal(reason: "it has no terminal") }
        let center = center ?? TerminalAttentionCenter()
        self.center = center
        let runner = try part.makeTerminal(for: id, services: services, attention: center)
        runner.launchArguments = { [weak self] in self?.launchArguments(for: $0) ?? [] }
        runners[id] = runner
        return runner
    }

    func toggle(_ id: SessionID) async { if isShown { await close(id) } else { await open(id) } }

    /// "Open in terminal": stops the headless process (between turns only) and runs the TUI on the same Session.
    /// `line`: what it runs first. A refused or failed launch forgets it: it's this launch's, not the Runner's.
    func open(_ id: SessionID, running line: String? = nil) async {
        let agent = harnesses.harness(of: id).agentName
        guard harnesses.driver(of: id).terminal != nil else { return needs.show("Couldn't open the terminal: not available for \(agent) yet.") }
        guard !processes.isStarting(id) else { return needs.show("Couldn't switch: the Session is starting. Try again in a moment.") }
        do { try await draftCheckout.checkOut(id) } catch { return needs.show("\(error)") }
        needs.commitDraft(id)
        guard let folder = needs.folder(id) else { return }
        guard processes[id]?.isTurnActive != true else { return needs.show("Couldn't switch: a turn is running. Stop it or wait for it to finish.") }
        guard let services = await needs.services() else { return }
        let runner: EmbeddedTerminalRunner
        do { runner = try self.runner(for: id, services) } catch { return needs.show("Couldn't start \(agent): \(error)") }
        // The terminal can't continue from an earlier message (`--resume-session-at` is `-p` only).
        rewinds.undo(id)
        show(true, for: id)
        if runner.isProcessRunning { return }
        launching = id
        defer { launching = nil }
        if let rt = processes[id], rt.runner.isProcessRunning {
            await rt.runner.shutdown()
            services.pool.remove(id)
        }
        guard let launch = harnesses.driver(of: id).terminal?.nextLaunch(of: id, after: runner) else { return }
        do {
            try await services.pool.start(runner, launch, cwd: folder) { try await runner.start(launch, cwd: folder, prompt: line) }
        } catch { needs.show("Couldn't start the terminal: \(error)")
        }
    }

    /// Back to the native composer: stops the TUI; the next prompt resumes headless.
    func close(_ id: SessionID) async {
        show(false, for: id)
        guard let runner = runners[id], runner.isProcessRunning else { return }
        await runner.shutdown()
        await needs.services()?.pool.remove(id)
    }

    /// Terminal fallback: switches the Session to the terminal (between turns) and runs `line` there.
    func run(_ line: String, in id: SessionID) async {
        guard harnesses.driver(of: id).terminal != nil else { return }
        guard processes[id]?.isTurnActive != true else { return needs.show("Couldn't run \(line): wait for the turn to finish, or stop it.") }
        if let runner = runners[id], runner.isProcessRunning {
            show(true, for: id)
            do { try await runner.send(line) } catch { needs.show("Couldn't run \(line) in the terminal: \(error)") }
            return
        }
        await open(id, running: line)
    }
}
