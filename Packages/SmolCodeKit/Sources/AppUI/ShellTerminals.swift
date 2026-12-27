import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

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

// MARK: Terminals (ADR 0197)

extension AppModel {
    var selectedShellTerminals: ShellTerminals? { selectedSessionID.flatMap { shellTerminals[$0] } }
    var shellTerminalShown: Bool { toggles.sidePane.isShown(.shellTerminal) }
    /// A Session with a folder, or one whose terminals are open already.
    var canOpenShellTerminal: Bool { selectedSessionFolder != nil || selectedShellTerminals?.list.isEmpty == false }

    /// ⇧⌘T: shows the Session's terminal, starting one if it has none, or closes the pane when it's showing.
    func toggleShellTerminal() {
        if shellTerminalShown { toggles.sidePane.closePane(); return }
        dropClosedShellTerminals()
        if let id = selectedShellTerminals?.active { showShellTerminal(id) } else { newShellTerminal() }
    }

    /// A new shell in the Session's folder, in a tab of its own. Only ever from a click or a shortcut (principle 1).
    func newShellTerminal() {
        guard let session = selectedSessionID, let folder = selectedSessionFolder else { return }
        dropClosedShellTerminals()
        let terminal = ShellTerminal(folder: folder, supervisor: services.supervisor,
                                     account: driver(of: session).environment(of: accounts.account(of: session)))
        terminal.onEnd = { [weak self, weak terminal] in
            if let terminal { self?.closeShellTerminal(terminal) }
        }
        shellTerminals[session, default: ShellTerminals()].add(terminal)
        toggles.sidePane.show(.shellTerminal)
        terminal.focus()
    }

    func showShellTerminal(_ id: SessionID) {
        guard let session = selectedSessionID else { return }
        shellTerminals[session]?.show(id)
        toggles.sidePane.show(.shellTerminal)
        shellTerminals[session]?.shown?.focus()
    }

    /// A tab's ×: asks first when a program is running in it.
    func askToCloseShellTerminal(_ terminal: ShellTerminal) {
        if terminal.runsProgram { terminalToClose = terminal } else { closeShellTerminal(terminal) }
    }

    /// Ends the shell and takes its tab away. Without terminals left, the Session's Terminal tab goes too.
    func closeShellTerminal(_ terminal: ShellTerminal) {
        Task { await terminal.close() }
        if terminalToClose === terminal { terminalToClose = nil }
        guard let session = shellTerminals.first(where: { $0.value.list.contains { $0 === terminal } })?.key else { return }
        let pane = toggles.sidePane
        if session == selectedSessionID, shellTerminals[session]?.list.count == 1 {
            pane.close(.shellTerminal)
            // The last tab stays while the pane slides out: `dropClosedShellTerminals` takes it away.
            if !pane.isOpen { closingShellTerminal = (session, terminal.id); return }
        }
        removeShellTerminal(terminal.id, of: session)
    }

    private func removeShellTerminal(_ id: SessionID, of session: SessionID) {
        shellTerminals[session]?.remove(id)
        if shellTerminals[session]?.list.isEmpty == true { shellTerminals[session] = nil }
    }

    /// Also when the tab's view is gone.
    func dropClosedShellTerminals() {
        guard let (session, id) = closingShellTerminal else { return }
        closingShellTerminal = nil
        removeShellTerminal(id, of: session)
    }

    /// The pane's tabs are the same for every Session, so the Terminal tab may have been closed from one without
    /// terminals: a running shell gets it back. A new Session left before its first prompt can't be opened again, so
    /// its shells end.
    func shellTerminalSelectionChanged(from left: SessionID?) {
        dropClosedShellTerminals()
        if let left, drafts[left] != nil, let terminals = shellTerminals.removeValue(forKey: left) {
            for terminal in terminals.list { Task { await terminal.close() } }
        }
        terminalToClose = nil
        if selectedShellTerminals != nil { toggles.sidePane.keep(.shellTerminal) }
    }

    func shellTerminalOpen(in root: URL) -> Bool {
        let root = root.standardizedFileURL.path
        return shellTerminals.values.flatMap(\.list).contains {
            let path = $0.folder.standardizedFileURL.path
            return !$0.isClosed && (path == root || path.hasPrefix(root + "/"))
        }
    }

    /// Before the app quits.
    func closeAllShellTerminals() async {
        await withTaskGroup(of: Void.self) { group in
            for terminal in shellTerminals.values.flatMap(\.list) { group.addTask { await terminal.close() } }
        }
    }
}

/// On the pane, not the tab's view, which may not exist while another tab shows.
struct CloseShellTerminalDialog: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog("Close this terminal?",
                                   isPresented: Binding { model.terminalToClose != nil } set: { if !$0 { model.terminalToClose = nil } },
                                   presenting: model.terminalToClose) { terminal in
            Button("Close Terminal", role: .destructive) { model.closeShellTerminal(terminal) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A program is still running in it. Closing the terminal stops it.")
        }
    }
}

/// The side pane's Terminal tab: the Session's active terminal. A Session without one gets a button, so that choosing a
/// Session or launching the app never starts a shell.
struct ShellTerminalPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let terminal = model.selectedShellTerminals?.shown {
                VStack(alignment: .leading, spacing: 0) {
                    if case .failed(let why) = terminal.state {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .font(.ui(.callout)).foregroundStyle(.textSecondary).textSelection(.enabled)
                            .padding(theme.spacing.m)
                    }
                    ShellTerminalSurface(terminal: terminal, look: look, shown: model.shellTerminalShown) {
                        // The pane closed on it: back to the composer. Another tab took its place: nowhere.
                        if !model.toggles.sidePane.isOpen { model.composer.requestFocus() }
                    }
                    .padding(.leading, theme.spacing.m).padding(.vertical, theme.spacing.s)
                }
            } else {
                ContentUnavailableView {
                    Label("Terminal", systemImage: "terminal")
                } description: {
                    Text("A shell in this Session's folder.")
                } actions: {
                    Button("New Terminal") { model.newShellTerminal() }
                }
            }
        }
        .onDisappear { model.dropClosedShellTerminals() }
    }

    private var look: ShellTerminalLook {
        let font = NSFont.uiMono(size: theme.type.ui)
        if theme.surface == .ink {
            let p = theme.palette
            return ShellTerminalLook(font: font, text: NSColor(hex: p.text), background: NSColor(hex: p.content),
                                     caret: NSColor(hex: p.text), ansi: p.ansi(dark: theme.isDarkInk).map { NSColor(hex: $0) })
        }
        // The system surface has no shades of its own: the default palette's hues on the system's background.
        let dark = colorScheme == .dark
        var p = dark ? Palette() : .light
        p.content = dark ? "#1E1E1E" : "#FFFFFF"
        return ShellTerminalLook(font: font, text: .textColor, background: .textBackgroundColor, caret: .textColor,
                                 ansi: p.ansi(dark: dark).map { NSColor(hex: $0) })
    }
}
