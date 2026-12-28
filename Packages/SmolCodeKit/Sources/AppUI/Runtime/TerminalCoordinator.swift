import AppCore
import Foundation
import Layouts
import Observation
import Runners

/// The terminal Strategy (ADR 0027: the backup; switching happens between turns): the harness's TUI on a Session, in the embedded terminal,
/// in place of its headless process. The two never run at once (`SessionLifecycle`).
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
    /// The Sessions whose terminal has a process, as their Runners last said.
    private var up: Set<SessionID> = []
    /// The Sessions whose terminal is starting (the launching state).
    private(set) var launching: Set<SessionID> = []
    /// Attention states of terminal Sessions, from their program status (OSC 7501, ADR 0164). Nil until first use.
    @ObservationIgnored private(set) var center: TerminalAttentionCenter?

    @ObservationIgnored private let lifecycle: SessionLifecycle
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let draftCheckout: DraftCheckoutCoordinator
    @ObservationIgnored private let rewinds: RewindCoordinator
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let toggles: ToggleState
    @ObservationIgnored private let motion: MotionSettings
    @ObservationIgnored private let needs: Needs

    init(lifecycle: SessionLifecycle, harnesses: HarnessRegistry, processes: RuntimeCoordinator, draftCheckout: DraftCheckoutCoordinator,
         rewinds: RewindCoordinator, defaults: UserDefaults, toggles: ToggleState, motion: MotionSettings, needs: Needs) {
        self.lifecycle = lifecycle
        self.harnesses = harnesses
        self.processes = processes
        self.draftCheckout = draftCheckout
        self.rewinds = rewinds
        self.defaults = defaults
        self.toggles = toggles
        self.motion = motion
        self.needs = needs
    }

    /// Whoever reads whether it runs hears of its end, also when nobody closed it (`/exit`, a crash): the Runner itself isn't observed.
    subscript(_ id: SessionID?) -> EmbeddedTerminalRunner? {
        _ = up
        return id.flatMap { runners[$0] }
    }

    /// The terminal has the Session: its process runs, or is on its way.
    func isRunning(_ id: SessionID) -> Bool { self[id]?.isProcessRunning == true || lifecycle.phase(of: id) == .starting(.terminal) }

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
        let states = runner.state  // ends with the Runner
        Task { [weak self, weak runner] in
            for await _ in states {
                guard let self, let runner else { return }
                if runner.isProcessRunning != up.contains(id) { if runner.isProcessRunning { up.insert(id) } else { up.remove(id) } }
            }
        }
        return runner
    }

    func toggle(_ id: SessionID) async { if isShown { await close(id) } else { await open(id) } }

    /// "Open in terminal": stops the headless process (between turns only) and runs the TUI on the same Session.
    func open(_ id: SessionID) async { await open(id, running: nil) }

    /// Terminal fallback: switches the Session to the terminal (between turns) and runs `line` there.
    func run(_ line: String, in id: SessionID) async {
        guard harnesses.driver(of: id).terminal != nil else { return }
        await open(id, running: line)
    }

    /// `line`: what it runs first. A refused or failed launch forgets it: it's this launch's, not the Runner's.
    private func open(_ id: SessionID, running line: String?) async {
        guard hasTerminal(id), !refusesDuringTurn(id, line) else { return }
        do {
            // A line can't go along with a launch that has begun, and isn't typed into a TUI that isn't up yet.
            try await lifecycle.start(.terminal, id, joining: line == nil) { [self] in await launch(id, running: line) }
        } catch { needs.show("\(line.map { "Couldn't run \($0)" } ?? "Couldn't switch"): \(error)") }
    }

    /// False, and says so, when the harness has none.
    private func hasTerminal(_ id: SessionID) -> Bool {
        if harnesses.driver(of: id).terminal != nil { return true }
        needs.show("Couldn't open the terminal: not available for \(harnesses.harness(of: id).agentName) yet.")
        return false
    }

    /// True, and says so, while a headless turn runs.
    private func refusesDuringTurn(_ id: SessionID, _ line: String?) -> Bool {
        guard processes[id]?.isTurnActive == true else { return false }
        needs.show(line.map { "Couldn't run \($0): wait for the turn to finish, or stop it." }
                   ?? "Couldn't switch: a turn is running. Stop it or wait for it to finish.")
        return true
    }

    /// The Session's one start (`SessionLifecycle`), in order. Shows what goes wrong itself, once for everyone who waits for it.
    private func launch(_ id: SessionID, running line: String?) async {
        if let runner = runners[id], runner.isProcessRunning {
            show(true, for: id)
            guard let line else { return }
            do { try await runner.send(line) } catch { needs.show("Couldn't run \(line) in the terminal: \(error)") }
            return
        }
        defer { draftCheckout.startEnded(id) }
        do { try await draftCheckout.checkOut(id, in: needs.folder(id)) } catch { return needs.show("\(error)") }
        guard hasTerminal(id) else { return }  // another agent was picked while git worked
        needs.commitDraft(id)
        guard let folder = needs.folder(id), let services = await needs.services()?.ready(for: harnesses.driver(of: id)) else { return }
        let runner: EmbeddedTerminalRunner
        do { runner = try self.runner(for: id, services) } catch {
            return needs.show("Couldn't start \(harnesses.harness(of: id).agentName): \(error)")
        }
        // No turn starts from here on, but one may have before.
        if refusesDuringTurn(id, line) { return }
        // The terminal can't continue from an earlier message (`--resume-session-at` is `-p` only).
        rewinds.undo(id)
        show(true, for: id)
        launching.insert(id)
        defer { launching.remove(id) }
        if let rt = processes[id], rt.runner.isProcessRunning {
            await rt.runner.shutdown()
            services.pool.remove(id)
        }
        guard let launch = harnesses.driver(of: id).terminal?.nextLaunch(of: id, after: runner) else { return }
        do {
            try await services.pool.start(runner, launch, cwd: folder) { try await runner.start(launch, cwd: folder, prompt: line) }
        } catch {
            needs.show("Couldn't start the terminal: \(error)")
        }
    }

    /// Back to the native composer: stops the TUI, once it's up if it's on its way; the next prompt resumes headless.
    func close(_ id: SessionID) async {
        show(false, for: id)
        if lifecycle.phase(of: id) == .starting(.terminal) {
            await lifecycle.startEnded(id)
            show(false, for: id)
        }
        guard let runner = runners[id], runner.isProcessRunning else { return }
        await runner.shutdown()
        await needs.services()?.pool.remove(id)
    }
}
