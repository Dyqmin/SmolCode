import AppCore
import Foundation
import Layouts
import Observation
import Runners

/// A Session's terminals in the side pane (ADR 0197), and the one that shows. Kept for this run.
@MainActor struct ShellTerminals {
    private(set) var list: [ShellTerminal] = []
    private(set) var active: SessionID?
    /// "Terminal", "Terminal 2"…: a number stays with its terminal while others close.
    private var numbers: [SessionID: Int] = [:]

    var shown: ShellTerminal? { list.first { $0.id == active } }

    func title(of id: SessionID) -> String {
        let n = numbers[id] ?? 1
        return n == 1 ? "Terminal" : "Terminal \(n)"
    }

    mutating func add(_ terminal: ShellTerminal) {
        numbers[terminal.id] = (1...).first { !numbers.values.contains($0) }
        list.append(terminal)
        active = terminal.id
    }

    mutating func show(_ id: SessionID) {
        if list.contains(where: { $0.id == id }) { active = id }
    }

    /// The one after it shows, or the one before.
    mutating func remove(_ id: SessionID) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list.remove(at: i)
        numbers[id] = nil
        if active == id { active = list.isEmpty ? nil : list[min(i, list.count - 1)].id }
    }
}

/// The side pane's plain shells (ADR 0197): each Session's, and their tabs.
@MainActor @Observable
final class ShellTerminalStore {
    struct Needs {
        var selected: @MainActor () -> SessionID?
        var folder: @MainActor (SessionID) -> URL?
        /// The Session hasn't had its first prompt.
        var isDraft: @MainActor (SessionID) -> Bool
        var services: @MainActor () -> RunnerServices
    }

    private(set) var bySession: [SessionID: ShellTerminals] = [:]
    /// Its × was clicked while a program runs in it: asks first.
    var toClose: ShellTerminal?
    /// The pane's last tab was closed and was this terminal: it stays in the bar while the pane slides out.
    @ObservationIgnored private var closing: (session: SessionID, terminal: SessionID)?

    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let accounts: AccountStore
    @ObservationIgnored private let pane: SidePaneState
    @ObservationIgnored private let needs: Needs

    init(harnesses: HarnessRegistry, accounts: AccountStore, pane: SidePaneState, needs: Needs) {
        self.harnesses = harnesses
        self.accounts = accounts
        self.pane = pane
        self.needs = needs
    }

    /// The selected Session's.
    var selected: ShellTerminals? { needs.selected().flatMap { bySession[$0] } }
    /// The side pane shows them.
    var isShown: Bool { pane.isShown(.shellTerminal) }
    /// A Session with a folder, or one whose terminals are open already.
    var canOpen: Bool { needs.selected().flatMap(needs.folder) != nil || selected?.list.isEmpty == false }

    /// ⇧⌘T: shows the Session's terminal, starting one if it has none, or closes the pane when it's showing.
    func toggle() {
        if isShown { pane.closePane(); return }
        dropClosed()
        if let id = selected?.active { show(id) } else { new() }
    }

    /// A new shell in the Session's folder, in a tab of its own. Only ever from a click or a shortcut (principle 1).
    func new() {
        guard let session = needs.selected(), let folder = needs.folder(session) else { return }
        dropClosed()
        let terminal = ShellTerminal(folder: folder, supervisor: needs.services().supervisor,
                                     account: harnesses.driver(of: session).environment(of: accounts.account(of: session)))
        terminal.onEnd = { [weak self, weak terminal] in
            if let terminal { self?.close(terminal) }
        }
        bySession[session, default: ShellTerminals()].add(terminal)
        pane.show(.shellTerminal)
        terminal.focus()
    }

    func show(_ id: SessionID) {
        guard let session = needs.selected() else { return }
        bySession[session]?.show(id)
        pane.show(.shellTerminal)
        bySession[session]?.shown?.focus()
    }

    /// A tab's ×: asks first when a program is running in it.
    func askToClose(_ terminal: ShellTerminal) {
        if terminal.runsProgram { toClose = terminal } else { close(terminal) }
    }

    /// Ends the shell and takes its tab away. Without terminals left, the Session's Terminal tab goes too.
    func close(_ terminal: ShellTerminal) {
        Task { await terminal.close() }
        if toClose === terminal { toClose = nil }
        guard let session = bySession.first(where: { $0.value.list.contains { $0 === terminal } })?.key else { return }
        if session == needs.selected(), bySession[session]?.list.count == 1 {
            pane.close(.shellTerminal)
            // The last tab stays while the pane slides out: `dropClosed` takes it away.
            if !pane.isOpen { closing = (session, terminal.id); return }
        }
        remove(terminal.id, of: session)
    }

    private func remove(_ id: SessionID, of session: SessionID) {
        bySession[session]?.remove(id)
        if bySession[session]?.list.isEmpty == true { bySession[session] = nil }
    }

    /// Also when the tab's view is gone.
    func dropClosed() {
        guard let (session, id) = closing else { return }
        closing = nil
        remove(id, of: session)
    }

    /// The pane's tabs are the same for every Session, so the Terminal tab may have been closed from one without
    /// terminals: a running shell gets it back. A new Session left before its first prompt can't be opened again, so
    /// its shells end.
    func selectionChanged(from left: SessionID?) {
        dropClosed()
        if let left, needs.isDraft(left), let terminals = bySession.removeValue(forKey: left) {
            for terminal in terminals.list { Task { await terminal.close() } }
        }
        toClose = nil
        if selected != nil { pane.keep(.shellTerminal) }
    }

    func isOpen(in root: URL) -> Bool {
        let root = root.standardizedFileURL.path
        return bySession.values.flatMap(\.list).contains {
            let path = $0.folder.standardizedFileURL.path
            return !$0.isClosed && (path == root || path.hasPrefix(root + "/"))
        }
    }

    /// Before the app quits.
    func closeAll() async {
        await withTaskGroup(of: Void.self) { group in
            for terminal in bySession.values.flatMap(\.list) { group.addTask { await terminal.close() } }
        }
    }
}
