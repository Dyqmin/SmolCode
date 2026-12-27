import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

/// On the pane, not the tab's view, which may not exist while another tab shows.
struct CloseShellTerminalDialog: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog("Close this terminal?",
                                   isPresented: Binding { model.shells.toClose != nil } set: { if !$0 { model.shells.toClose = nil } },
                                   presenting: model.shells.toClose) { terminal in
            Button("Close Terminal", role: .destructive) { model.shells.close(terminal) }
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
            if let terminal = model.shells.selected?.shown {
                VStack(alignment: .leading, spacing: 0) {
                    if case .failed(let why) = terminal.state {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .font(.ui(.callout)).foregroundStyle(.textSecondary).textSelection(.enabled)
                            .padding(theme.spacing.m)
                    }
                    ShellTerminalSurface(terminal: terminal, look: look, shown: model.shells.isShown) {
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
                    Button("New Terminal") { model.shells.new() }
                }
            }
        }
        .onDisappear { model.shells.dropClosed() }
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
