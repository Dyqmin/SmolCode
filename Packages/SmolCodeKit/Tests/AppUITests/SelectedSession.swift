import CommandSystem
import Runners
@testable import AppUI

/// The app names the Session of all it starts (ADR 0232). Most tests have one Session, the selected one.
extension AppModel {
    @discardableResult
    func send(_ prompt: String) async -> Bool {
        guard let id = selectedSessionID else { return false }
        return await send(prompt, to: id)
    }

    func sendTyped(_ text: String) async { if let id = selectedSessionID { await sendTyped(text, in: id) } }
    func run(_ entry: CommandEntry, args: String) async { if let id = selectedSessionID { await run(entry, args: args, in: id) } }
    func interrupt() async { if let id = selectedSessionID { await interrupt(id) } }
    func switchModel(to name: String) async { if let id = selectedSessionID { await switchModel(to: name, for: id) } }
    func showContextReport() async { if let id = selectedSessionID { await showContextReport(id) } }
    func showUsageReport() async { if let id = selectedSessionID { await commandWork.showUsageReport(id) } }
}
