import AppCore
import AppKit
import Layouts
import SwiftUI

/// The app shell: renders the active Layout file through the Component registry (layouts.md).
public struct AppRootView: View {
    @State private var model: AppModel?
    @State private var startupError: String?
    @State private var registry = DefaultComponents.makeRegistry()

    @State private var providedModel = false
    @AppStorage(AppearanceMode.key) private var appearance: AppearanceMode = .dark
    @State private var systemAppearance = SystemAppearance()
    @AppStorage(ThemeStore.selectionKey) private var presetID = ThemeStore.defaultPresetID
    @AppStorage(ThemeStore.codeSelectionKey) private var codePresetID = ThemeStore.inheritID
    @AppStorage(ThemeStore.codeAppearanceKey) private var codeAppearance = ThemeStore.inheritID
    @State private var themes = ThemeStore(folder: AppPaths.launch.themes)

    public init() { AppearanceMode.migrate() }

    /// Hosts a given model (tests, previews). The default init builds one with the standard paths.
    public init(model: AppModel) {
        _model = State(initialValue: model)
        _providedModel = State(initialValue: true)
        AppearanceMode.migrate()
    }

    public var body: some View {
        Group {
            if let model, model.otherInstanceRunning {
                ContentUnavailableView("\(AppIdentity.name) is already open", systemImage: "macwindow.on.rectangle",
                                       description: Text("Another copy is running. Quit it, then open this one again."))
            } else if let model {
                @Bindable var model = model
                LayoutView(node: model.layouts.layout.root, registry: registry)
                    // The title bar is hidden: the Layout starts at the window's top edge, under the traffic
                    // lights; the bars make room for them (ADR 0190).
                    .ignoresSafeArea(.container, edges: .top)
                    .overlay(alignment: .topLeading) { WindowControls().ignoresSafeArea() }
                    .overlay(alignment: .topTrailing) { SidePaneToggle().ignoresSafeArea() }
                    .sheet(item: Bindable(model.usage).report) { report in
                        Group {
                            switch report {
                            case .context(let report): ContextReportView(report: report)
                            case .usage(let text): UsageReportView(text: text)
                            }
                        }
                        .themedPresentation(theme)
                    }
                    // Here, not on the sidebar: it opens with the sidebar hidden too.
                    .sheet(item: Bindable(model.workspaces).editor) { mode in WorkspaceEditor(mode: mode).environment(model).themedPresentation(theme) }
                    .sheet(isPresented: Bindable(model.workspaces).showManager) { WorkspaceManager().environment(model).themedPresentation(theme) }
                    .modifier(SessionRenameAlert(model: model))
                    .sheet(isPresented: $model.showModelPicker) { ModelPickerSheet().environment(model).themedPresentation(theme) }
                    .sheet(isPresented: $model.showWorktrees) { WorktreesSheet().environment(model).themedPresentation(theme) }
                    .sheet(item: Bindable(model.connectors).editor) { request in MCPEditorSheet(id: request.id).environment(model).themedPresentation(theme) }
                    .sheet(item: $model.sessionSearch) { scope in
                        SessionSearchView(search: SessionSearchModel(app: model, scope: scope)).environment(model)
                            .themedPresentation(theme)
                    }
                    .sheet(item: $model.findInFilesRequest) { request in
                        FindInFilesView(find: FindInFilesModel(folder: request.folder)).environment(model)
                            .codeThemed()
                            .themedPresentation(codeTheme ?? theme)
                    }
                    .environment(\.paneRoot, paneRoot(model))
                    .focusedSceneValue(\.appModel, model)
                    .environment(model)
                    .environment(model.toggles)
                    .environment(model.motion)
            } else if let startupError {
                ContentUnavailableView("Can't open the index", systemImage: "exclamationmark.triangle",
                                       description: Text(startupError))
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        // A new preset rebuilds the views: fonts read from `Theme.current` aren't observed (ADR 0089).
        .id("\(presetID)-\(codePresetID)-\(tone.rawValue)-\(codeTone.rawValue)")
        .font(.ui(.body))
        .environment(\.theme, theme)
        .environment(\.codeTheme, codeTheme)
        .modifier(WindowSurface(theme: theme))
        // The app's appearance, Settings included: forced dark or light, or nil to follow the system (ADR 0124).
        .onChange(of: appearance, initial: true) {
            NSApp.appearance = switch appearance {
            case .dark: NSAppearance(named: .darkAqua)
            case .light: NSAppearance(named: .aqua)
            case .system: nil
            }
            systemAppearance.refresh()
        }
        .task {
            if providedModel, let model { model.start(); return }
            themes.startWatching()
            guard model == nil else { return }
            do {
                let m = try AppModel(paths: .launch)
                m.start()
                if m.otherInstanceRunning, Self.activateOtherInstance() {
                    NSApp.terminate(nil)  // the first copy keeps its processes; this one just hands over
                    return
                }
                model = m
            } catch {
                startupError = String(describing: error)
            }
        }
    }
}

extension AppRootView {
    /// What each pane's views get, as this view's own would: SwiftUI's environment ends at a pane (ADR 0202).
    private func paneRoot(_ model: AppModel) -> PaneRoot {
        let theme = theme, codeTheme = codeTheme
        return PaneRoot(unavailable: model.selectedSessionID == nil ? [.sidePane] : []) { content in
            let themed = content.font(.ui(.body)).tint(theme.palette.accentColor)
            return AnyView(Group { if theme.surface == .ink { themed.themedText(theme) } else { themed } }
                .environment(\.theme, theme)
                .environment(\.codeTheme, codeTheme)
                .environment(model).environment(model.toggles).environment(model.motion))
        }
    }

    /// Dark or light: the Appearance, or the system's when it follows the system.
    private var tone: InkTone { appearance.tone(system: systemAppearance.tone) }

    /// The chosen preset, on its own surface, in the Appearance's tone (ADR 0124). Kept in `Theme.current` for
    /// code outside the environment.
    private var theme: Theme {
        let t = themes.preset(presetID).theme.resolved(tone: tone)
        if Theme.current != t { Theme.current = t }
        return t
    }

    /// The code views' tone (ADR 0125): the app's, or their own Appearance.
    private var codeTone: InkTone {
        AppearanceMode(rawValue: codeAppearance)?.tone(system: systemAppearance.tone) ?? tone
    }

    /// The code theme's preset in the code tone (ADR 0125), or nil while both inherit the app's. Kept in
    /// `Theme.code`.
    private var codeTheme: Theme? {
        let inheritsPreset = codePresetID == ThemeStore.inheritID
        let t = inheritsPreset && codeTone == tone ? nil
            : themes.preset(inheritsPreset ? presetID : codePresetID).theme.resolved(tone: codeTone)
        if Theme.code != t { Theme.code = t }
        return t
    }

    /// Brings the other running copy (same bundle ID) to the front. False when none is found.
    @MainActor static func activateOtherInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != me }) else { return false }
        return other.activate()
    }
}

/// Registers the built-in components (layouts.md, "Component registry").
@MainActor
public enum DefaultComponents {
    public static func makeRegistry() -> ComponentRegistry {
        let r = ComponentRegistry()
        r.register(.sessionList, title: "Sessions") { _ in SessionListView() }
        r.register(.transcript, title: "Transcript") { _ in TranscriptView() }
        r.register(.terminal, title: "Terminal") { _ in TerminalPane() }
        r.register(.sessionHeader, title: "Session header") { _ in SessionHeaderView() }
        r.register(.sidebarBar, title: "Sidebar bar") { _ in SidebarBar() }
        r.register(.topBar, title: "Session bar") { _ in TopBar() }
        r.register(.environmentCard, title: "Environment") { _ in EnvironmentCard() }
        r.register(.composer, title: "Composer") { _ in ComposerView() }
        r.register(.debugPanel, title: "Debug", sidePanel: SidePanelSpec(defaultWidth: 340, range: 280...640)) { _ in DebugPanel() }
        r.register(.contextMeter, title: "Context meter") { _ in ContextMeterView() }
        r.register(.diffView, title: "Changes (retired)") { _ in EmptyView() }  // ADR 0145
        r.register(.planView, title: "Plan") { _ in PlanView() }
        r.register(.sidePane, title: "Side pane", sidePanel: SidePanelSpec(defaultWidth: 640, range: 300...1400)) { _ in SidePane() }
        r.register(.filesPanel, title: "Files (now a side pane tab)") { _ in EmptyView() }  // ADR 0194
        r.register(.sideChat, title: "Side chat (now a side pane tab)") { _ in EmptyView() }  // ADR 0194
        return r
    }
}

extension FocusedValues {
    @Entry var appModel: AppModel?
}

/// Menu commands for the app (hosted by the app target's `.commands`). They act on the focused window's
/// model, and the menu bar makes every shortcut discoverable.
public struct AppCommands: Commands {
    @FocusedValue(\.appModel) private var model

    public init() {}

    public var body: some Commands {
        CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        CommandGroup(replacing: .newItem) {
            Button("New Session") { model?.newSessionFromTopBar() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model == nil)
        }
        CommandGroup(after: .newItem) {
            Button("Switch Workspace…") { model?.workspaces.showSwitcher = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(model == nil)
            Button("Import Session…") { model?.sessionSearch = .unsorted }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model?.workspaces.currentID == nil)
        }
        CommandMenu("Go") {
            Button("Find Session…") { model?.sessionSearch = .workspace }
                .keyboardShortcut("k", modifiers: .command).disabled(model == nil)
            Button("Next Session That Needs You") { model?.selectNextNeedsYou() }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(model?.attention.needsYou.isEmpty ?? true)
            Divider()
            // ⌃1…⌃9: the Workspaces in the Workspace menu's order (ADR 0090).
            ForEach(Array((model?.workspaces.sidebar.workspaces ?? []).prefix(9).enumerated()), id: \.offset) { i, ws in
                Button(ws.name) { model?.workspaces.switchTo(index: i) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
            }
        }
        CommandMenu("Session") {
            Button(model?.terminals.isShown == true ? "Back to Native Composer" : "Open in Terminal") {
                guard let model, let id = model.selectedSessionID else { return }
                Task { await model.terminals.toggle(id) }
            }
            .keyboardShortcut("j", modifiers: .command)
            .disabled(model.map { $0.hasTerminal($0.selectedSessionID) } != true)
            Button("Stop Turn") {
                guard let model, let id = model.selectedSessionID else { return }
                Task { await model.interrupt(id) }
            }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(model?.selectedRuntime?.isTurnActive != true)
            Button(model.map { m in m.selectedSessionID.map { m.remoteControl.wanted.contains($0) } ?? false } == true
                   ? "Turn Off Remote Control" : "Turn On Remote Control") {
                guard let model, let id = model.selectedSessionID else { return }
                Task { await model.remoteControl.set(!model.remoteControl.wanted.contains(id), for: id) }
            }
            .disabled(!(model?.remoteControl.isAvailable(model?.selectedSessionID) ?? false))
            // The card beside the transcript hides in narrow windows; the link stays reachable here.
            Button("Open Remote Control Link") {
                if let id = model?.selectedSessionID, let url = model?.remoteControl.links[id] { NSWorkspace.shared.open(url) }
            }
            .disabled(model?.selectedSessionID.flatMap { model?.remoteControl.links[$0] } == nil)
            Button("Rename Session…") { if let id = model?.selectedSessionID { model?.startRenaming(id) } }
                .disabled(model?.selectedSession == nil)
            Button("Fork Session") { if let id = model?.selectedSessionID { Task { await model?.forks.fork(id) } } }
                .disabled(!(model?.canFork(model?.selectedSessionID) ?? false))
            Button(model?.filesPanelOpen == true ? "Hide Files" : "Show Files") { model?.toggleFilesPanel() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model?.selectedSessionFolder == nil)
            Button(model?.changesPanelOpen == true ? "Hide Changes" : "Show Changes") { model?.toggleChangesPanel() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(model?.selectedSessionFolder == nil)
            Button(model?.shells.isShown == true ? "Hide Terminal" : "Show Terminal") { model?.shells.toggle() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model?.shells.canOpen != true)
            Button("New Terminal") { model?.shells.new() }
                .disabled(model?.selectedSessionFolder == nil)
            Button("Find in Files…") { model?.findInFiles() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model?.selectedSessionFolder == nil)
            Button(model?.sideChats.isPanelOpen == true ? "Hide Side Chat" : "Show Side Chat") { model?.sideChats.togglePanel() }
                .keyboardShortcut(";", modifiers: .command)
                .disabled(model?.selectedSessionID == nil)
            Button(model?.toggles.sidePane.cover.wanted == true ? "Show the Chat" : "Maximize Side Pane") {
                model?.toggles.sidePane.cover.toggle()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(model?.selectedSessionID == nil || model?.toggles.sidePane.isOpen != true)
            Button("New Side Chat") { model?.sideChats.new() }
                .disabled(!(model?.sideChats.canStart ?? false))
            Divider()
            FolderActions(folder: model?.selectedSessionFolder)
            Divider()
            Button("Worktrees…") { model?.showWorktrees = true }.disabled(model == nil)
            Button("Re-sort by Recent Activity") { model?.attention.resort() }
        }
        CommandGroup(before: .sidebar) {
            Button(model?.toggles.sidebarVisible == false ? "Show Sidebar" : "Hide Sidebar") { model?.toggles.sidebarVisible.toggle() }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(model?.toggles.asideVisible(environmentCardAside) == true ? "Hide Environment" : "Show Environment") {
                model?.toggles.toggleAside(environmentCardAside)
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(model?.canToggleEnvironment != true)
        }
        CommandGroup(after: .toolbar) {
            Button(model?.showDebug == true ? "Hide Debug" : "Show Debug") { model?.showDebug.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(model == nil)
        }
    }
}

/// The system's light or dark (ADR 0124), observed. While the app's own appearance is unset it's
/// `NSApp.effectiveAppearance`; while it's forced (Appearance › Dark or Light) the code views may still match the
/// system (ADR 0125), so it's read from the system's setting, which posts a notification when it changes.
@MainActor @Observable
final class SystemAppearance {
    private(set) var tone: InkTone = .dark
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var themeChanged: (any NSObjectProtocol)?

    init() {
        refresh()
        observation = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        themeChanged = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Reads the system's tone again (also after the app's appearance changes).
    func refresh() {
        let tone: InkTone
        if let app = NSApp, app.appearance == nil {
            tone = Self.tone(of: app.effectiveAppearance)
        } else {
            tone = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        }
        if self.tone != tone { self.tone = tone }
    }

    static func tone(of appearance: NSAppearance) -> InkTone {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? .light : .dark
    }
}
