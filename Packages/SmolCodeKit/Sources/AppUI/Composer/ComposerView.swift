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
    @State private var picker: PickerModel?
    @Namespace private var glass
    /// Prompt history (⌃R): its own Picker with a search field, above the composer.
    @State private var history: PickerModel?
    @State private var historyAll = false
    /// Bumped to give the keyboard back to the text field, e.g. when prompt history closes: its search field
    /// had the keyboard, and removing it leaves the window with no focused field.
    @State private var focusRequest = 0

    // What's typed is the model's: the Session's composer and the floating one show the same.
    private var draft: ComposerDraft { model.composer.draft }
    private var text: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }
    private var chip: CommandEntry? {
        get { draft.chip }
        nonmutating set { draft.chip = newValue }
    }
    private var shellMode: Bool {
        get { draft.shellMode }
        nonmutating set { draft.shellMode = newValue }
    }
    private var shellHistoryIndex: Int? {
        get { draft.shellHistoryIndex }
        nonmutating set { draft.shellHistoryIndex = newValue }
    }
    private var pickerDismissed: Bool {
        get { draft.pickerDismissed }
        nonmutating set { draft.pickerDismissed = newValue }
    }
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
                                if let history {
                                    HistoryPanel(model: history, allProjects: $historyAll,
                                                 project: model.historyProject.map { URL(fileURLWithPath: $0).lastPathComponent }) {
                                        closeHistory()
                                    }
                                    .frame(maxWidth: .infinity).frame(height: 340)
                                    .raisedPanel(theme)
                                    .background { ClickRegion.Marker(region: floating) }
                                    .offset(y: -(340 + 8))
                                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottomLeading)))
                                } else if pickerOpen, let picker {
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
            .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: pickerOpen)
            .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: runtime?.waiting?.id ?? model.plans.pending(in: id)?.id ?? model.nestedWork.nestedRequest(of: id)?.waiting.id)
            // Covered by the maximized side pane, its shortcuts (⌘↩, an approval's) are off.
            .disabled(floating == nil && model.toggles.sidePane.cover.settled)
            .onChange(of: text) { _, new in if acts { textChanged(new) } }
            .onChange(of: historyAll) { history?.refresh() }
            .onChange(of: model.composer.focusRequest) {
                // While the side pane covers the chat, `SidePane` says where the request goes.
                let pane = model.toggles.sidePane
                if floating != nil || !(pane.isOpen && pane.cover.wanted) { focusRequest += 1 }
            }
            .onChange(of: model.composer.insert) { _, new in
                guard floating == nil, let new else { return }
                let gap = text.isEmpty || text.last?.isWhitespace == true ? "" : " "
                text += gap + new
                model.composer.insert = nil
            }
            .onChange(of: model.composer.prefill) { _, new in
                guard floating == nil, let new else { return }
                text = new
                model.composer.prefill = nil
            }
            .onAppear {
                makePicker()
                if let q = SlashCommandRules.query(for: text, dismissed: pickerDismissed) { picker?.query = q }
                // A prefill set while switching Sessions (a fork from your message) arrives before this view.
                if floating == nil, let prefill = model.composer.prefill { text = prefill; model.composer.prefill = nil }
            }
        }
    }

    /// Long or multi-line text takes the field's full width, with the buttons on a row under it (the design's
    /// `.cmp.multi`). One custom layout, so the text view keeps its identity (and the keyboard) when it switches.
    private var multiline: Bool { text.contains("\n") || text.count > 70 || height > 30 }  // raw: 30 is past one 22 pt line

    private func field(_ runtime: SessionRuntime?) -> some View {
        ComposerFieldLayout(multiline: multiline, spacing: theme.spacing.xxs) {
            Button(action: attachFiles) { Image(systemName: "plus") }
                .buttonStyle(WashButtonStyle(shape: .circle, size: theme.controls.composerSend - 2))  // raw: the design's 36 pt
                .help("Attach files: images go with the message, other files as @mentions")
                .accessibilityLabel("Attach files")
            HStack(alignment: .bottom, spacing: theme.spacing.s) {
                if shellMode {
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
                if let chip {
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
                ComposerTextView(text: Bindable(draft).text, height: $height, placeholder: placeholder(runtime), monospaced: shellMode,
                                 focusRequest: focusRequest, folder: model.selectedSessionFolder?.path,
                                 onFileAction: { model.perform($1, onMention: $0) }, onKey: handleKey,
                                 onImages: shellMode ? nil : { attach($0) })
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
                    .disabled(chip == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && (shellMode || (nothingToSendAlone && nextStepAnswer == nil && openOffer == nil)))
                    .help(shellMode ? "Run (Return)" : "Send (Return)").accessibilityLabel(shellMode ? "Run" : "Send")
                    .padding(.leading, theme.spacing.xxs)
            }
        }
        .padding(floating == nil ? theme.spacing.s - 1 : 0)  // raw: the design's 7 pt inset
        .modifier(ComposerFieldSurface(floating: floating != nil,
                                       radius: multiline ? theme.radius.panel - theme.spacing.xs : theme.radius.panel))
    }

    /// Nothing waits that an empty field would send by itself: command output, code comments, images. Quotes need a message.
    private var nothingToSendAlone: Bool {
        let id = model.selectedSessionID
        return model.shellCommands.attached(to: id).isEmpty && model.composer.comments(of: id).isEmpty && model.composer.images(of: id).isEmpty
    }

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
                if !mentions.isEmpty {
                    let gap = text.isEmpty || text.last?.isWhitespace == true ? "" : " "
                    text += gap + mentions.joined(separator: " ") + " "
                }
                focusRequest += 1
            }
        }
    }

    private var pickerOpen: Bool {
        chip == nil && !shellMode && model.selectedSessionID != nil && SlashCommandRules.query(for: text, dismissed: pickerDismissed) != nil && !(picker?.rows.isEmpty ?? true)
    }

    private func makePicker() {
        guard picker == nil else { return }
        let model = model
        picker = PickerModel(placeholder: "Commands",
                             source: { model.commands(of: model.selectedSessionID).map(model.commands.pickerEntries) ?? [] },
                             recency: { model.commands.recency }) { entry in
            accept(entry.id)
        }
    }

    private func placeholder(_ runtime: SessionRuntime?) -> String {
        if let chip, text.isEmpty { return chip.argumentHint ?? chip.summary ?? "" }
        if shellMode, let id = model.selectedSessionID {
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

    private func textChanged(_ new: String) {
        if draft.fillingFromHistory { draft.fillingFromHistory = false } else { shellHistoryIndex = nil }
        if !shellMode, chip == nil, new.hasPrefix("!") {
            model.motion.animate { shellMode = true }
            text = String(new.dropFirst())
            return
        }
        if pickerDismissed, !SlashCommandRules.dismissalStillApplies(to: new) { pickerDismissed = false }
        if let q = SlashCommandRules.query(for: new, dismissed: pickerDismissed) {
            picker?.refresh()
            picker?.query = q
        }
    }

    private func accept(_ entryID: String) {
        guard let entry = model.commands(of: model.selectedSessionID)?.entry(id: entryID) else { return }
        model.motion.animate { chip = entry }
        text = ""
    }

    /// Layered keys: with the Picker open, arrows move, Return/Tab accept, Esc closes it. Otherwise Return
    /// sends, Esc interrupts, and Backspace in an empty field turns the Chip back into text.
    private func openHistory() {
        let model = model
        // Return puts the prompt in the composer, ⇥ switches scope (ADRs 0093, 0101).
        history = PickerModel(placeholder: "Recent prompts", search: { [historyAll = $historyAll] q in
            model.historySearch(q, allProjects: historyAll.wrappedValue)
        }, onChoose: { entry in
            closeHistory()
            restore(entry.keywords)
        }, onTab: { [historyAll = $historyAll] _ in
            if model.historyProject != nil { historyAll.wrappedValue.toggle() }
        })
    }

    /// Closes prompt history (Tab, Return or Esc) and puts the cursor back in the composer.
    private func closeHistory() {
        history?.cancel()
        history = nil
        focusRequest += 1
    }

    /// Puts a prompt back in the composer; a leading `/command` becomes its Chip again.
    private func restore(_ prompt: String) {
        if let commands = model.commands(of: model.selectedSessionID), let (entry, args) = SlashCommandRules.split(prompt, commands) {
            model.motion.animate { chip = entry }
            text = args
        } else {
            chip = nil
            text = prompt
        }
        pickerDismissed = true
    }

    private func handleKey(_ key: ComposerKey) -> Bool {
        if key == .history { openHistory(); return true }
        if key == .shiftTab, let id = model.selectedSessionID { Task { await model.cycleMode(for: id) }; return true }
        if pickerOpen, let picker {
            switch key {
            case .up: picker.move(-1); return true
            case .down: picker.move(1); return true
            case .enter, .tab: picker.chooseHighlighted(); return true
            case .escape: pickerDismissed = true; return true
            case .backspaceOnEmpty, .history, .shiftTab: return false
            }
        }
        if shellMode, key == .up || key == .down, shellHistoryIndex != nil || (key == .up && text.isEmpty) {
            return browseShellHistory(back: key == .up)
        }
        switch key {
        case .enter: submit(); return true
        case .escape:
            // Layered: an open jump-bar popover closes first; only then does Esc stop the turn.
            if model.workspaces.closeSwitcher() { return true }
            if floating != nil { draft.floatingOpen = false; return true }  // ⌘. stops the turn
            if let offer = openOffer { model.nestedWork.answerOffer(offer, .here); return true }
            stopTurn(); return true
        case .backspaceOnEmpty:
            if shellMode { model.motion.animate { shellMode = false }; return true }
            guard let chip else { return false }
            model.motion.animate { self.chip = nil }
            text = "/" + chip.name
            pickerDismissed = true
            return true
        default: return false
        }
    }

    /// ↑ shows the previous command, ↓ the next one, past the newest back to an empty field.
    private func browseShellHistory(back: Bool) -> Bool {
        let history = model.shellCommands.history
        guard !history.isEmpty else { return false }
        let next = back ? min((shellHistoryIndex ?? -1) + 1, history.count - 1) : (shellHistoryIndex ?? 0) - 1
        draft.fillingFromHistory = true
        if next < 0 {
            shellHistoryIndex = nil
            text = ""
        } else {
            shellHistoryIndex = next
            text = history[history.count - 1 - next]
        }
        return true
    }

    /// The first answer of the next step card at the transcript's end (ADR 0143), while a reply can be sent.
    private var nextStepAnswer: String? {
        guard let id = model.selectedSessionID, model.transcript?.sessionID == id,
              model.runtime(for: id)?.isTurnActive != true else { return nil }
        return model.transcript?.shownNextStep?.answers.first?.label
    }

    /// The "New Session / Do it here" card Claude waits on (ADR 0205): ⌘↩ and Esc answer it from an empty field.
    private var openOffer: String? {
        guard let id = model.selectedSessionID, text.isEmpty, chip == nil else { return nil }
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

    /// False when there was nothing to send. It goes to the Session selected now, not when the task runs.
    private func send(orAnswer: Bool) -> Bool {
        guard let id = model.selectedSessionID else { return false }
        let args = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if orAnswer, chip == nil, !shellMode, args.isEmpty, nothingToSendAlone, let offer = openOffer {
            model.nestedWork.answerOffer(offer, .newSession)
            return true
        }
        if orAnswer, chip == nil, !shellMode, args.isEmpty, nothingToSendAlone, let answer = nextStepAnswer {
            Task { await model.send(answer, to: id) }
            return true
        }
        if let chip {
            self.chip = nil
            text = ""
            Task { await model.run(chip, args: args, in: id) }
            return true
        }
        if shellMode {
            guard !args.isEmpty else { return false }
            text = ""
            shellHistoryIndex = nil
            // Stays in shell mode for the next command; Backspace leaves it.
            model.shellCommands.run(args, for: id, in: model.shellFolder(id))
            return true
        }
        // Return on an empty field with commands, code comments or images attached sends just them: Claude looks
        // at the output or the images, or reads the comments as what to do (ADR 0114).
        guard !args.isEmpty || !nothingToSendAlone else { return false }
        text = ""
        pickerDismissed = false
        Task { await model.sendTyped(args, in: id) }
        return true
    }
}
