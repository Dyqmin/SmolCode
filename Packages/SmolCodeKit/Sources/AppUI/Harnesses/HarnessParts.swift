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
