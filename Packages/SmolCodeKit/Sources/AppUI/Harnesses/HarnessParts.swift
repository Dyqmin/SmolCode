import AppCore
import Foundation
import Runners

// What a harness may have and must do something for (ADR 0232), beside its Connectors (ADR 0229). Each is an optional part of the driver: being
// there is what makes it available, so no flag can promise one that nothing does.

/// It can break down what fills the context.
@MainActor
protocol HarnessContextReport: AnyObject {
    /// Asks the Session's running process.
    func contextReport(from runtime: SessionRuntime) async throws -> ContextReport
}

/// A Session can be followed from the phone or the web (ADR 0064).
@MainActor
protocol HarnessRemoteControl: AnyObject {
    /// Turns it on or off for as long as the process runs. Returns the page to follow it on, when it's on and known.
    func setRemoteControl(_ on: Bool, in runtime: SessionRuntime) async throws -> URL?
}

/// Its TUI can take over a Session, in the embedded terminal, and runs the commands the app doesn't know.
@MainActor
protocol HarnessTerminal: AnyObject {
    /// Throws when the harness isn't installed.
    func makeTerminal(for id: SessionID, services: RunnerServices, attention: TerminalAttentionCenter) throws -> EmbeddedTerminalRunner
    func terminalArguments(for id: SessionID, remoteControl: Bool) -> [String]
    /// How the TUI starts on the Session now: new, resumed or forked.
    func nextLaunch(of id: SessionID, after runner: (any SessionRunner)?) -> SessionLaunch
}

/// It saves the files as they were at each message, and can bring them back with a rewind (ADR 0059).
@MainActor
protocol HarnessFileRestore: AnyObject {
    /// Whether they were saved at this prompt.
    func canRestoreFiles(to prompt: String, in transcript: URL) async -> Bool
    /// Brings them back in the Session's folder. Its own process mustn't run. Throws a sentence for the user (`HarnessRefusal`) or an error.
    func restoreFiles(of id: SessionID, to prompt: String, in folder: URL, services: RunnerServices) async throws
}

/// It can plan first, and proposes the plan for approval (ADRs 0072, 0236).
@MainActor
protocol HarnessPlanMode: AnyObject {
    func isPlanMode(_ id: SessionID) -> Bool
    /// As soon as the harness can: in the running process, else with the next turn or start.
    func setPlanMode(_ on: Bool, for id: SessionID) async
    /// What accepting a plan does, for its button.
    func acceptanceSummary(in id: SessionID) -> String
    /// The modes a plan can be accepted into instead, the suggested one first.
    func acceptanceModes(in id: SessionID) -> [SessionMode]
    /// The plan in the Session's transcript that still waits for an answer, for one that outlives its process (ADR 0236). Starts nothing.
    func waitingPlan(of id: SessionID) async -> ProposedPlan?
    /// Carries the answer out: the plan mode is left or kept, and a request that waits is answered. Returns what goes to the agent as the next message, for
    /// one that waits for no answer.
    func answer(_ answer: PlanAnswer, to plan: ProposedPlan, in id: SessionID) async -> String?
}

enum PlanAnswer: Equatable, Sendable {
    /// Carry it out; with a mode: in that one, for the rest of the Session.
    case accept(then: SessionMode?)
    /// Keep planning, with what the user said about it (may be empty).
    case revise(String)
    /// Don't follow it, and wait for the user.
    case reject
}
