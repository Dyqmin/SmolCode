import AppKit
import CommandSystem
import Layouts
import Observation
import SwiftUI

/// What's typed in the composer. In the model, not the view, since two views show it: the Session's composer and, over
/// a maximized Files or Changes tab, the floating one (ADR 0200).
@MainActor @Observable
final class ComposerDraft {
    var text = ""
    /// The accepted command, shown as a Chip left of the text view (commands.md, "The Chip").
    var chip: CommandEntry?
    /// `!` typed at the start: Return runs the text as a shell command (ADR 0068).
    var shellMode = false
    /// ↑ in shell mode walks back through earlier commands (ADR 0070): how far back, nil when not browsing.
    @ObservationIgnored var shellHistoryIndex: Int?
    /// Set while history fills the field, so that change doesn't end browsing.
    @ObservationIgnored var fillingFromHistory = false
    var pickerDismissed = false
    /// The floating composer is open: it, not the covered one, follows what's typed.
    var floatingOpen = false

    /// What's typed, on one line; nil when there's nothing.
    var summary: String? {
        let typed = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let parts = [chip.map { "/" + $0.name } ?? (shellMode ? "!" : nil), typed.isEmpty ? nil : typed].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

extension AppModel {
    /// The composer floats over the side pane: it's maximized, on a tab without a field of its own, and the Session takes
    /// messages here.
    var composerFloats: Bool {
        let pane = toggles.sidePane
        guard pane.isOpen, pane.cover.wanted, let tab = pane.selected.flatMap(SidePaneTab.with), tab.floatsComposer,
              let id = selectedSessionID else { return false }
        let terminal = terminal(for: id)
        if showsTerminal, terminal?.isProcessRunning == true { return false }
        return !(runtime(for: id) == nil && terminal == nil && activity.isRunning(id))  // running in another terminal
    }

    /// What waits in the composer besides code comments: quotes, attached code, images, command output.
    var pendingAttachmentCount: Int {
        pendingQuotes.count + pendingExcerpts.count + pendingImages.count + attachedShell.count
    }
}

/// The composer over a maximized side pane (ADR 0200): a small bar that grows into the composer when clicked, and shrinks
/// back on a click outside it, Esc or Send. What's typed stays.
struct FloatingComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Namespace private var morph
    @State private var region = ClickRegion()

    /// The room it takes at the pane's bottom, for what scrolls under it.
    static func room(_ theme: Theme) -> CGFloat { barHeight(theme) + 2 * theme.spacing.l }
    private static func barHeight(_ theme: Theme) -> CGFloat { theme.controls.composerSend + theme.spacing.s }

    var body: some View {
        let draft = model.composerDraft
        ZStack(alignment: .bottom) {
            if model.composerFloats {
                if draft.floatingOpen {
                    ComposerView(floating: region)
                        .padding(theme.spacing.s)
                        .background { surface }
                        .background { ClickRegion.Marker(region: region) }
                        .frame(maxWidth: theme.readableWidth)
                        .transition(.opacity)
                        .onAppear { region.watch { close() } }
                        .onDisappear { region.stop() }
                } else {
                    bar(draft).transition(.opacity)
                }
            }
        }
        .padding(.horizontal, theme.spacing.xl)
        .padding(.bottom, theme.spacing.l)
        .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: draft.floatingOpen)
        .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: model.composerFloats)
        .onChange(of: model.composerFloats) { _, floats in if !floats { close() } }
    }

    private func close() {
        if model.composerDraft.floatingOpen { model.composerDraft.floatingOpen = false }
    }

    /// One surface for both sizes: it grows, the contents fade.
    private var surface: some View {
        Color.clear
            .fieldSurface(theme, radius: theme.radius.panel - theme.spacing.xs)
            .shadow(color: .black.opacity(theme.isDarkInk ? 0.4 : 0.12), radius: 16, y: 6)
            .matchedGeometryEffect(id: "surface", in: morph)
    }

    private func bar(_ draft: ComposerDraft) -> some View {
        let comments = model.pendingComments.count, others = model.pendingAttachmentCount
        let typed = draft.summary
        return HStack(spacing: theme.spacing.xs) {
            Button { draft.floatingOpen = true } label: {
                HStack(spacing: theme.spacing.s) {
                    Text(typed ?? status).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(typed == nil ? .textSecondary : .textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if comments > 0 {
                        badge("text.bubble", "\(comments) comment\(comments == 1 ? "" : "s")")
                    }
                    if others > 0 {
                        badge("paperclip", "\(others)").accessibilityLabel("\(others) attached")
                    }
                }
                .font(.ui(size: theme.type.secondary))
                .padding(.leading, theme.spacing.ml)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Write to \(model.agentName(model.selectedSessionID)) without leaving this file")
            MicButton(dictation: model.dictation)
        }
        .padding(.trailing, theme.spacing.xs)
        .frame(width: 340, height: Self.barHeight(theme))  // raw: the bar's own width
        .background { surface }
    }

    private func badge(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: theme.spacing.xs) {
            Image(systemName: symbol)
            Text(text).fixedSize()
        }
        .font(.ui(size: theme.type.uiSmall, weight: .medium))
        .foregroundStyle(.tint)
        .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
        .background(.tint.opacity(0.15), in: Capsule(style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        guard let id = model.selectedSessionID else { return "" }
        let agent = model.agentName(id)
        if model.startingPrompts[id] != nil { return "Starting \(agent)…" }
        if model.runtime(for: id)?.waitsMidTurn == true { return "\(agent) is waiting for you" }
        switch model.runtime(for: id)?.state {
        case .running?: return "\(agent) is working…"
        case .awaitingApproval?: return "\(agent) is waiting for you"
        default: return "Message \(agent)"
        }
    }
}

/// Notices clicks in the window outside some views. The click still does what it does there. Popovers and menus are
/// windows of their own, so a click in one doesn't count.
@MainActor
final class ClickRegion {
    private let views = NSHashTable<NSView>.weakObjects()
    private var monitor: Any?

    func watch(outside: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, self.isOutside(event) { outside() }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func isOutside(_ event: NSEvent) -> Bool {
        let here = views.allObjects.filter { $0.window != nil && $0.window === event.window }
        return !here.isEmpty && !here.contains { $0.convert($0.bounds, to: nil).contains(event.locationInWindow) }
    }

    /// Goes behind a view that belongs to the region.
    struct Marker: NSViewRepresentable {
        let region: ClickRegion?

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            region?.views.add(view)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}
    }
}
