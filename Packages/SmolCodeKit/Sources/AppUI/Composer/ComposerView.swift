import AppCore
import AppKit
import CommandSystem
import Layouts
import Runners
import SwiftUI

/// The native composer, the main input (ADR 0027): a real Mac text view (spell check, dictation, Writing
/// Tools). Return sends, Shift-Return inserts a newline, Esc interrupts the running turn.
struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// Set for the one floating over a maximized side pane (ADR 0200): what counts as a click inside it.
    var floating: ClickRegion?
    @State private var height: CGFloat = 22
    @State private var input = ComposerInput()
    @Namespace private var glass
    // What's typed is the model's: the Session's composer and the floating one show the same.
    private var draft: ComposerDraft { model.composer.draft }
    /// Of the two, the one that follows what's typed.
    private var acts: Bool { floating != nil || !draft.floatingOpen }

    var body: some View {
        if let id = model.selectedSessionID, !(model.terminals.isShown && model.terminals[id]?.isProcessRunning == true) {
            let runtime = model.runtime(for: id)
            let viewOnly = runtime == nil && model.activity.isRunning(id) && model.terminals[id] == nil
                && model.has(.knowsOtherProcesses, id)  // else sending says when another process has it open
            GlassEffectContainer(spacing: theme.spacing.s) {
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    if let failure = runtime?.failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(TintedIconLabelStyle(tint: .red)).font(.ui(.callout))
                            .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.s)
                            .raisedPanel(theme)
                    }
                    if let waiting = runtime?.waiting ?? model.plans.pending(in: id).map(SessionRuntime.Waiting.plan) {
                        // The Plan view has the same buttons.
                        if !(waiting.isPlan && model.plans.isShown) {
                            WaitingCard(id: id, runtime: runtime, waiting: waiting)
                                .id(waiting.id)
                                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
                        }
                    } else if let asked = model.nestedWork.nestedRequest(of: id) {
                        WaitingCard(id: asked.child, runtime: asked.runtime, waiting: asked.waiting,
                                    from: (asked.title, { model.openForkParent(asked.child) }))
                            .id(asked.waiting.id)
                            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
                    }
                    if viewOnly {
                        Label("Running in another terminal. This Session is view-only here until it stops.", systemImage: "eye")
                            .font(.ui(.callout)).foregroundStyle(.textSecondary)
                            .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .floatingGlass(theme)
                    } else {
                        ComposerAttachments()
                        OpenPlanLink()
                        field(runtime).glassEffectID("composer", in: glass)
                            // The Picker floats above the field (its bottom 8 pt over the field's top), so opening
                            // it doesn't change the composer's height or move the transcript.
                            .overlay(alignment: .topLeading) {
                                if let history = input.history {
                                    HistoryPanel(model: history, allProjects: Bindable(input).historyAll,
                                                 project: model.historyProject.map { URL(fileURLWithPath: $0).lastPathComponent }) {
                                        input.closeHistory()
                                    }
                                    .frame(maxWidth: .infinity).frame(height: 340)
                                    .raisedPanel(theme)
                                    .background { ClickRegion.Marker(region: floating) }
                                    .offset(y: -(340 + 8))
                                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottomLeading)))
                                } else if input.pickerOpen, let picker = input.picker {
                                    let h = min(CGFloat(picker.rows.count) * 44 + 16, 300)
                                    PickerListView(model: picker)
                                        .frame(maxWidth: .infinity).frame(height: h)
                                        .raisedPanel(theme)
                                        .glassEffectID("picker", in: glass)
                                        .background { ClickRegion.Marker(region: floating) }
                                        .offset(y: -(h + 8))
                                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottomLeading)))
                                }
                            }
                        ComposerControls(id: id)
                    }
                }
            }
            .modifier(ComposerPlace(floating: floating != nil))
            .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: input.pickerOpen)
            .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: runtime?.waiting?.id ?? model.plans.pending(in: id)?.id ?? model.nestedWork.nestedRequest(of: id)?.waiting.id)
            // Covered by the maximized side pane, its shortcuts (⌘↩, an approval's) are off.
            .disabled(floating == nil && model.toggles.sidePane.cover.settled)
            .onChange(of: draft.text) { _, new in if acts { input.textChanged(new) } }
            .onChange(of: input.historyAll) { input.history?.refresh() }
            .onChange(of: model.composer.focusRequest) {
                // While the side pane covers the chat, `SidePane` says where the request goes.
                let pane = model.toggles.sidePane
                if floating != nil || !(pane.isOpen && pane.cover.wanted) { input.focus() }
            }
            .onChange(of: model.composer.insert) { _, new in
                guard floating == nil, let new else { return }
                draft.add(new)
                model.composer.insert = nil
            }
            .onChange(of: model.composer.prefill) { _, new in
                guard floating == nil, let new else { return }
                draft.text = new
                model.composer.prefill = nil
            }
            .onAppear {
                input.start(inputNeeds)
                // A prefill set while switching Sessions (a fork from your message) arrives before this view.
                if floating == nil, let prefill = model.composer.prefill { draft.text = prefill; model.composer.prefill = nil }
            }
        }
    }

    /// Long or multi-line text takes the field's full width, with the buttons on a row under it (the design's
    /// `.cmp.multi`). One custom layout, so the text view keeps its identity (and the keyboard) when it switches.
    private var multiline: Bool { draft.text.contains("\n") || draft.text.count > 70 || height > 30 }  // raw: 30 is past one 22 pt line

    private func field(_ runtime: SessionRuntime?) -> some View {
        ComposerFieldLayout(multiline: multiline, spacing: theme.spacing.xxs) {
            Button(action: attachFiles) { Image(systemName: "plus") }
                .buttonStyle(WashButtonStyle(shape: .circle, size: theme.controls.composerSend - 2))  // raw: the design's 36 pt
                .help("Attach files: images go with the message, other files as @mentions")
                .accessibilityLabel("Attach files")
            HStack(alignment: .bottom, spacing: theme.spacing.s) {
                if draft.shellMode {
                    Text("!")
                        .font(.uiMono(.callout).weight(.semibold))
                        .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
                        .background(Color.primary.opacity(0.1), in: Capsule(style: .continuous))
                        // Centered on the first line: the same band as the round buttons (36 pt).
                        .frame(height: theme.controls.composerSend - 2)
                        .help("Shell mode: Return runs this in the Session's folder. Backspace leaves it.")
                        .accessibilityLabel("Shell mode")
                        .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
                }
                if let chip = draft.chip {
                    Text("/" + chip.name)
                        .font(.ui(.callout).weight(.medium))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
                        .background(.tint.opacity(0.15), in: Capsule(style: .continuous))
                        // Centered on the first line: the same band as the round buttons (36 pt).
                        .frame(height: theme.controls.composerSend - 2)
                        .accessibilityLabel("Command \(chip.name)")
                        .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
                }
                ComposerTextView(text: Bindable(draft).text, height: $height, placeholder: placeholder(runtime), monospaced: draft.shellMode,
                                 focusRequest: input.focusRequest, folder: model.selectedSessionFolder?.path,
                                 onFileAction: { model.perform($1, onMention: $0) }, onKey: handleKey,
                                 onImages: draft.shellMode ? nil : { attach($0) })
                    .frame(height: min(max(height, 22), 180))
                    // One line (22 pt) padded to the round buttons' height, so a single line sits centered in the
                    // row; longer text grows upward.
                    .padding(.vertical, (theme.controls.composerSend - 2 - 22) / 2)  // raw: 22 is one line of the text view
            }
            .padding(.horizontal, theme.spacing.xs)
            HStack(spacing: theme.spacing.xxs) {
                MicButton(dictation: model.dictation)
                if runtime?.isTurnActive == true {
                    Button { stopTurn() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(WashButtonStyle(shape: .circle, size: theme.controls.composerSend - 2))  // raw: 36 pt
                        .help("Stop this turn (Esc)").accessibilityLabel("Stop")
                }
                Button { submit(orAnswer: true) } label: { Image(systemName: "arrow.up").font(.ui(size: theme.type.ui, weight: .bold)) }
                    .buttonStyle(WashButtonStyle(prominent: true, shape: .circle, size: theme.controls.composerSend - 2))  // raw: 36 pt
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(submission(orAnswer: true) == .nothing)
                    .help(draft.shellMode ? "Run (Return)" : "Send (Return)").accessibilityLabel(draft.shellMode ? "Run" : "Send")
                    .padding(.leading, theme.spacing.xxs)
            }
        }
        .padding(floating == nil ? theme.spacing.s - 1 : 0)  // raw: the design's 7 pt inset
        .modifier(ComposerFieldSurface(floating: floating != nil,
                                       radius: multiline ? theme.radius.panel - theme.spacing.xs : theme.radius.panel))
    }

    private var waiting: ComposerWaiting { ComposerWaiting(for: model.selectedSessionID, in: model.composer, model.shellCommands) }

    private func attach(_ images: [PromptImage]) {
        if let id = model.selectedSessionID { model.composer.attach(images, for: id) }
    }

    /// The + button: files chosen in an open panel go into the text as `@path` mentions (relative to the
    /// Session's folder when inside it), the way the CLI reads attachments.
    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        let root = model.selectedSessionID.flatMap { model.shellFolder($0) }
        if let root { panel.directoryURL = URL(fileURLWithPath: root) }
        panel.begin { response in
            guard response == .OK else { return }
            // Images go with the message as images (ADR 0170); other files as @mentions.
            let (imageURLs, files) = (panel.urls.filter(ImageFiles.isImageFile), panel.urls.filter { !ImageFiles.isImageFile($0) })
            let mentions = files.map { url -> String in
                let path = url.path
                if let root, path.hasPrefix(root + "/") { return "@" + path.dropFirst(root.count + 1) }
                return "@" + path
            }
            MainActor.assumeIsolated {
                attach(imageURLs.compactMap(ImageFiles.image(fileAt:)))
                if !mentions.isEmpty { draft.add(mentions.joined(separator: " ") + " ") }
                input.focus()
            }
        }
    }

    private var inputNeeds: ComposerInput.Needs {
        let model = model
        return .init(draft: model.composer.draft,
                     commands: { model.commands(of: model.selectedSessionID) },
                     commandRows: { model.commands.pickerEntries($0) },
                     recency: { model.commands.recency },
                     prompts: { model.historySearch($0, allProjects: $1) },
                     hasProject: { model.historyProject != nil },
                     shellHistory: { model.shellCommands.history },
                     animate: { change in model.motion.animate { change() } })
    }

    private func placeholder(_ runtime: SessionRuntime?) -> String {
        if let chip = draft.chip, draft.text.isEmpty { return chip.argumentHint ?? chip.summary ?? "" }
        if draft.shellMode, let id = model.selectedSessionID {
            guard let root = model.shellFolder(id) else { return "Run a shell command" }
            var name = URL(fileURLWithPath: root).lastPathComponent
            let here = model.shellCommands.workingFolder(of: id, in: root)
            if let sub = ShellPaths.relative(here, to: (root as NSString).resolvingSymlinksInPath) { name += "/" + sub }
            return "Run a shell command in \(name)  ·  ↑ for earlier ones"
        }
        // Sent, but the process isn't taking it yet (the shell's PATH, a checkout, the spawn): not idle.
        let agent = model.agentName(model.selectedSessionID)
        if let id = model.selectedSessionID, model.prompts.starting[id] != nil { return "Starting \(agent)…" }
        if runtime?.waitsMidTurn == true { return "\(agent) is waiting for you" }
        switch runtime?.state {
        case .running?: return "\(agent) is working… \(floating == nil ? "Esc" : "⌘.") stops"
        case .awaitingApproval?: return "\(agent) is waiting for you"
        default: return "Message \(agent) — / for commands, ⌃R for history"
        }
    }

    private func handleKey(_ key: ComposerKey) -> Bool {
        switch input.handle(key) {
        case .handled: return true
        case .unhandled: return false
        case .submit: submit(); return true
        case .cycleMode:
            guard let id = model.selectedSessionID else { return false }
            Task { await model.cycleMode(for: id) }
            return true
        case .leave: leave(); return true
        }
    }

    /// Esc, layered: an open jump-bar popover closes first, then the floating composer (⌘. stops the turn there); an offer is
    /// declined; only then does it stop the turn.
    private func leave() {
        if model.workspaces.closeSwitcher() { return }
        if floating != nil { draft.floatingOpen = false; return }
        if let offer = openOffer { model.nestedWork.answerOffer(offer, .here); return }
        stopTurn()
    }

    /// The first answer of the next step card at the transcript's end (ADR 0143), while a reply can be sent.
    private var nextStepAnswer: String? {
        guard let id = model.selectedSessionID, model.transcript?.sessionID == id,
              model.runtime(for: id)?.isTurnActive != true else { return nil }
        return model.transcript?.shownNextStep?.answers.first?.label
    }

    /// The "New Session / Do it here" card Claude waits on (ADR 0205): ⌘↩ and Esc answer it from an empty field.
    private var openOffer: String? {
        guard let id = model.selectedSessionID, draft.text.isEmpty, draft.chip == nil else { return nil }
        return model.nested.openOffer(of: id)?.id
    }

    private func stopTurn() {
        if let id = model.selectedSessionID { Task { await model.interrupt(id) } }
    }

    /// Sends what's typed. `orAnswer` (⌘↩ or the send button, not Return): an empty field with nothing attached
    /// sends the next step card's first answer instead, like clicking it.
    private func submit(orAnswer: Bool = false) {
        let sent = send(orAnswer: orAnswer)
        if sent, floating != nil { draft.floatingOpen = false }
    }

    private func submission(orAnswer: Bool) -> ComposerSubmission {
        ComposerSubmission(text: draft.text, chip: draft.chip, shellMode: draft.shellMode, waiting: waiting,
                           cards: orAnswer ? .init(offer: openOffer, nextStep: nextStepAnswer) : nil)
    }

    /// False when there was nothing to send. It goes to the Session selected now, not when the task runs.
    private func send(orAnswer: Bool) -> Bool {
        guard let id = model.selectedSessionID else { return false }
        switch submission(orAnswer: orAnswer) {
        case .nothing: return false
        case .acceptOffer(let offer): model.nestedWork.answerOffer(offer, .newSession)
        case .answer(let answer): Task { await model.send(answer, to: id) }
        case .command(let entry, let args):
            draft.chip = nil
            draft.text = ""
            Task { await model.run(entry, args: args, in: id) }
        case .shell(let command):
            draft.text = ""
            draft.shellHistoryIndex = nil
            // Stays in shell mode for the next command; Backspace leaves it.
            model.shellCommands.run(command, for: id, in: model.shellFolder(id))
        case .message(let message):
            draft.text = ""
            draft.pickerDismissed = false
            Task { await model.sendTyped(message, in: id) }
        }
        return true
    }
}
