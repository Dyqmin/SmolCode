import AppCore
import AppKit
import Layouts
import SwiftUI

/// The window's top bar, across the full width (ADR 0041): space for the traffic lights, the sidebar toggle and
/// New Session, the jump bar on one line, then the Session's actions on the trailing edge. Small plain icons
/// with a hover wash, no glass capsules. The system title bar is hidden; the bar's background drags the window.
struct TopBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(ToggleState.self) private var toggles
    @Environment(\.theme) private var theme

    /// Matches the hidden title bar, so the traffic lights sit centered in the bar.
    static let height: CGFloat = 32
    /// Room for the traffic lights (close, minimize, zoom) at the leading edge.
    static let trafficLightsWidth: CGFloat = 72

    var body: some View {
        HStack(spacing: 2) {
            Color.clear.frame(width: Self.trafficLightsWidth, height: 1)
            Button { toggles.sidebarVisible.toggle() } label: {
                Label(toggles.sidebarVisible ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
            }
            .help(toggles.sidebarVisible ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)")
            .keyboardShortcut("s", modifiers: [.control, .command])
            .barControl()
            NewSessionMenu().barControl()
            BreadcrumbView().padding(.leading, 8)
            Spacer(minLength: 12)
            if let id = model.selectedSessionID { SessionActions(id: id) }
            Button { model.sessionSearch = .workspace } label: { Label("Find Session", systemImage: "magnifyingglass") }
                .help("Find a Session, here or in any Workspace (⌘K)")
                .barControl()
        }
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background {
            // Opaque like the top of the window surface: the split view's glass sidebar reaches up under the
            // bar and must not show through or cover it.
            (theme.surface == .ink ? Color.black : Color(nsColor: .windowBackgroundColor))
                .ignoresSafeArea()
        }
        .background {
            // Drags the window like a title bar; a double click zooms, as the system title bar does.
            Color.clear.contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .simultaneousGesture(TapGesture(count: 2).onEnded { NSApp.keyWindow?.performZoom(nil) })
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
        }
        .zIndex(1)  // above the split view below it in the Layout's stack
    }
}

/// The trailing actions for the selected Session: MCP servers, Changes, Terminal.
private struct SessionActions: View {
    @Environment(AppModel.self) private var model
    let id: SessionID

    var body: some View {
        MCPMenu(id: id).barControl()
        Button {
            if model.showsChanges { model.closeChanges() } else { model.showChanges() }
        } label: {
            Label(model.showsChanges ? "Back to Transcript" : "Changes", systemImage: "plus.forwardslash.minus")
        }
        .help(model.showsChanges ? "Back to the transcript (Esc)" : "Files this Session changed")
        .barControl()
        if model.launchingTerminal == id {
            ProgressView().controlSize(.mini).frame(width: 28, height: 24)
        } else if model.showsTerminal {
            Button { Task { await model.closeTerminal() } } label: {
                Label("Back to Native", systemImage: "text.bubble")
            }
            .help("Stop the terminal and continue in the native composer (⌘T)")
            .barControl()
        } else {
            Button { Task { await model.openInTerminal() } } label: {
                Label("Open in Terminal", systemImage: "apple.terminal")
            }
            .help("Continue this Session in the terminal (⌘T). Switching happens between turns.")
            .disabled(model.runtime(for: id)?.isTurnActive == true)
            .barControl()
        }
    }
}

/// New Session in one of the Workspace's repos, or in a chosen folder.
private struct NewSessionMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            let repos = model.currentWorkspaceID.flatMap { try? model.store.repos(of: $0) } ?? []
            ForEach(repos, id: \.self) { repo in
                Button(URL(fileURLWithPath: repo).lastPathComponent) { model.newSession(in: URL(fileURLWithPath: repo)) }
            }
            if !repos.isEmpty { Divider() }
            Button("Choose Folder…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                if panel.runModal() == .OK, let url = panel.url { model.newSession(in: url) }
            }
        } label: {
            Label("New Session", systemImage: "square.and.pencil").labelStyle(.iconOnly)
        }
        .help("New Session")
    }
}

/// A small plain icon with a hover wash (top bar buttons and menus).
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { BarButtonBody(configuration: configuration) }

    private struct BarButtonBody: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 13))
                .foregroundStyle(enabled ? .secondary : .quaternary)
                .frame(minWidth: 28, minHeight: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering && enabled ? 0.08 : 0)))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

extension View {
    /// Top bar styling for one button or menu. Applied per control, not to the bar, so popovers opened from
    /// the bar keep the normal styles.
    func barControl() -> some View {
        buttonStyle(BarButtonStyle()).menuStyle(.button).menuIndicator(.hidden)
    }
}
