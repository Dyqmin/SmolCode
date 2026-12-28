import AppCore
import AppKit
import CommandSystem
import Dictation
import Git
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
                        ImageAttachments()
                        ShellAttachments()
                        QuoteAttachments()
                        CommentAttachments()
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

enum ComposerKey { case up, down, enter, tab, shiftTab, escape, backspaceOnEmpty, history }

/// `NSTextView` in a scroll view, growing with its content.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    /// Shell mode types in the monospaced font (ADR 0068).
    var monospaced = false
    /// A change makes the text field first responder again (`ComposerView.focusRequest`).
    var focusRequest = 0
    /// The Session's folder: `@path` mentions of its files show as tokens (ADR 0141).
    var folder: String?
    /// A file token's click or menu item: its `@path` and the action.
    var onFileAction: (String, FileMentionAction) -> Void = { _, _ in }
    /// Returns true when the key was handled (layered keys live in ComposerView).
    var onKey: (ComposerKey) -> Bool
    /// Images pasted or dropped into the field (ADR 0170); nil leaves them to the text view.
    var onImages: (([PromptImage]) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SubmittingTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        // Chrome type at a step below prose, like the design's field (ADR 0100).
        textView.font = .ui(size: Theme.current.type.secondary)
        textView.textColor = ThemeText.color(.primary)
        textView.insertionPointColor = ThemeText.color(.primary)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 3)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onKey = onKey
        textView.onImages = onImages
        textView.placeholder = placeholder
        textView.setAccessibilityLabel("Message")

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        // A scroller only once the text outgrows the field's 180 pt cap (measure() switches it); a legacy
        // scroller would otherwise show a knob in a one-line field.
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        context.coordinator.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    /// The width it's given, at the height `measure()` found (the field's frame caps it). Without this, SwiftUI sized
    /// the scroll view through Auto Layout on every layout pass, every frame of a window resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: proposal.height ?? height)  // raw: 10, SwiftUI's own fallback width
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if context.coordinator.plainText != text {
            // Mentions of files become tokens (ADR 0141); typed text stays plain until it is set from outside.
            tv.textStorage?.setAttributedString(FileMentions.attributed(text, root: folder, attributes: tv.baseAttributes))
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            tv.typingAttributes = tv.baseAttributes
            // Text set from outside (dictation, a prefill, history): measure after this update. Changing the
            // height binding during `updateNSView` is dropped by SwiftUI, which left the field one line tall.
            let coordinator = context.coordinator
            DispatchQueue.main.async { coordinator.measure() }
        }
        tv.onKey = onKey
        tv.onImages = onImages
        tv.onFileAction = onFileAction
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            // Next turn: the view that had the keyboard (the history panel's field) is gone by then.
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
        let size = Theme.current.type.secondary
        let font: NSFont = monospaced ? .uiMono(size: size) : .ui(size: size)
        if tv.font != font { tv.font = font; tv.typingAttributes[.font] = font }
    }

    @MainActor static func baseAttributes(font: NSFont?) -> [NSAttributedString.Key: Any] {
        [.font: font ?? .ui(size: Theme.current.type.secondary), .foregroundColor: ThemeText.color(.primary)]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: SubmittingTextView?
        var focusRequest: Int
        init(_ parent: ComposerTextView) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }

        /// The message as typed: file tokens as their `@path`.
        var plainText: String {
            guard let storage = textView?.textStorage else { return "" }
            return FileMentions.plain(storage)
        }

        func textDidChange(_ notification: Notification) {
            parent.text = plainText
            measure()
        }

        /// Text typed after a token must not take its attributes (the attachment, its tooltip).
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView, FileMentions.tokenKeys.contains(where: { tv.typingAttributes[$0] != nil }) else { return }
            tv.typingAttributes = tv.baseAttributes
        }


        func measure() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            if abs(h - parent.height) > 0.5 { parent.height = h }
            tv.enclosingScrollView?.hasVerticalScroller = h > 180
        }
    }
}

final class SubmittingTextView: MentionTextView {
    var onKey: ((ComposerKey) -> Bool)?
    var placeholder = ""
    /// Images pasted or dropped (ADR 0170). Without a handler they're left to the text view.
    var onImages: (([PromptImage]) -> Void)?

    override func paste(_ sender: Any?) {
        if let onImages, ImageFiles.hasImages(.general) {
            let images = ImageFiles.images(from: .general)
            if !images.isEmpty { return onImages(images) }
        }
        super.paste(sender)
    }

    /// A plain-text view turns Paste off when the clipboard holds no text, so an image alone (a screenshot) never
    /// reached `paste(_:)`.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), onImages != nil, ImageFiles.hasImages(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// Image data as well as files can be dropped (ADR 0170).
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.png, .tiff].filter { !super.acceptableDragTypes.contains($0) }
    }

    private func takesImages(_ info: any NSDraggingInfo) -> Bool {
        onImages != nil && ImageFiles.hasImages(info.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesImages(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesImages(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if takesImages(sender), let onImages {
            let images = ImageFiles.images(from: sender.draggingPasteboard)
            if !images.isEmpty { onImages(images); return true }
        }
        return super.performDragOperation(sender)
    }

    var baseAttributes: [NSAttributedString.Key: Any] { ComposerTextView.baseAttributes(font: font) }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }  // input methods first
        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let key: ComposerKey? = switch event.keyCode {
        case 36 where mods.isEmpty: .enter
        case 76 where mods.isEmpty: .enter
        case 48 where mods.isEmpty: .tab
        case 48 where mods == .shift: .shiftTab  // ⇧⇥ cycles the permission mode (ADR 0103)
        case 53: .escape
        case 126 where mods.isEmpty: .up
        case 125 where mods.isEmpty: .down
        case 51 where string.isEmpty: .backspaceOnEmpty
        case 15 where mods == .control: .history  // ⌃R
        default: nil
        }
        if let key, onKey?(key) == true { return }
        // ⌃V pastes, like ⌘V, as in Claude Code's TUI (where it's the image paste); AppKit's is "page down".
        if mods == .control, event.charactersIgnoringModifiers?.lowercased() == "v" { return paste(nil) }
        // Unhandled Tab/arrows keep their text-view meaning; Return without a handler inserts a newline.
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: ThemeText.color(.tertiary), .font: font ?? .systemFont(ofSize: 13)]
        NSAttributedString(string: placeholder, attributes: attrs)
            .draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height))
    }
}

/// Prompt history (ADRs 0093, 0101): the search field with the scope (this folder or all folders, ⇥) beside it,
/// over the Picker. Return puts the prompt in the composer.
struct HistoryPanel: View {
    @Environment(\.theme) private var theme
    @Bindable var model: PickerModel
    @Binding var allProjects: Bool
    let project: String?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PickerView(model: model, onClose: close, accessory: AnyView(scope))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("Return puts it in the composer · ⇥ switches scope · Esc closes")
                .font(.ui(.caption2)).foregroundStyle(.textTertiary).padding(.bottom, theme.spacing.s)
        }
        .onAppear { if project == nil { allProjects = true } }
    }

    private var scope: some View {
        Button { allProjects.toggle() } label: {
            HStack(spacing: theme.spacing.s) {
                Text(allProjects ? "All folders" : project ?? "This folder").lineLimit(1)
                KeyCap("⇥")
            }
            .font(.ui(size: theme.type.uiSmall))
        }
        .buttonStyle(.chrome)
        .disabled(project == nil)
        .help("Switch between this folder's prompts and all (⇥)")
        .onChange(of: allProjects) { model.refresh() }
    }
}

/// A new Session's folder, changeable until the first prompt (ADR 0047): No folder, recent folders (with
/// search) or any folder. Like the desktop app's folder menu under the composer.
struct FolderChip: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var open = false

    var body: some View {
        let folder = model.drafts[id]?.folder
        Button { open = true } label: {
            CardIcon(symbol: folder == nil ? "folder.badge.questionmark" : "folder")
            HStack(spacing: theme.spacing.xs) {
                Text(folder?.lastPathComponent ?? "No folder").lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help(folder.map { "Works in \($0.path)" } ?? "No folder: \(model.agentName(id)) works in a scratch folder of its own")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            FolderPicker(model: model, id: id) { open = false }
        }
    }
}

private struct FolderPicker: View {
    let model: AppModel
    let id: SessionID
    let close: () -> Void
    @State private var picker: PickerModel?

    static let noFolder = "\u{1}none"
    static let openFolder = "\u{1}open"

    var body: some View {
        Group { if let picker { PickerView(model: picker, onClose: close).frame(width: 340, height: 320) } }
            .onAppear {
                picker = PickerModel(placeholder: "Search folders", source: { entries() }, recency: { [:] }) { entry in
                    close()
                    switch entry.id {
                    case Self.noFolder: model.setDraftFolder(nil, for: id)
                    case Self.openFolder:
                        // Not modal, and after the popover is gone: a modal panel run from inside a SwiftUI
                        // action could leave the app spinning (the freeze reported on 2026-11-27).
                        DispatchQueue.main.async {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.prompt = "Choose"
                            panel.begin { response in
                                guard response == .OK, let url = panel.url else { return }
                                MainActor.assumeIsolated { model.setDraftFolder(url, for: id) }
                            }
                        }
                    default: model.setDraftFolder(URL(fileURLWithPath: entry.id), for: id)
                    }
                }
            }
    }

    @MainActor private func entries() -> [PickerEntry] {
        let current = model.drafts[id]?.folder?.path
        var list = [PickerEntry(id: Self.noFolder, title: "No folder", subtitle: "A scratch folder of its own",
                                symbol: "folder.badge.questionmark", chosen: current == nil)]
        list += model.drafts.folderChoices(in: model.workspaces.currentID).map { path in
            PickerEntry(id: path, title: URL(fileURLWithPath: path).lastPathComponent,
                        subtitle: (path as NSString).abbreviatingWithTildeInPath,
                        symbol: "folder", keywords: path, chosen: path == current)
        }
        list.append(PickerEntry(id: Self.openFolder, title: "Open Folder…", symbol: "folder.badge.plus", keywords: "open browse"))
        return list
    }
}

/// A new Session's branch (ADR 0060): stay on the checked-out branch, switch the folder to another, or work
/// in a new worktree made from it. Applied at the first prompt. Shown only when the folder is in git.
struct BranchChip: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var open = false

    var body: some View {
        let draft = model.drafts[id]
        let branch = draft?.branch ?? draft?.repo?.currentBranch ?? "Detached"
        let worktree = draft?.worktree == true
        Button { open = true } label: {
            CardIcon(symbol: worktree ? "square.split.bottomrightquarter" : "arrow.triangle.branch")
            HStack(spacing: theme.spacing.xs) {
                Text(worktree ? "\(branch) · New worktree" : branch).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help(worktree ? "\(model.agentName(id)) works in a new worktree made from \(branch); the folder stays as it is"
                       : "The branch \(model.agentName(id)) works on. Another branch is checked out at the first message.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            BranchPicker(model: model, id: id) { open = false }
        }
    }
}

private struct BranchPicker: View {
    @Environment(\.theme) private var theme
    let model: AppModel
    let id: SessionID
    let close: () -> Void
    @State private var picker: PickerModel?
    @State private var worktree = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $worktree) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("New worktree")
                    Text("Work on a copy; the folder stays on its branch").font(.ui(.caption)).foregroundStyle(.textSecondary)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.horizontal, theme.spacing.ml).padding(.top, theme.spacing.m).padding(.bottom, theme.spacing.xs)
            .onChange(of: worktree) { _, on in
                let draft = model.drafts[id]
                model.drafts.setBranch(draft?.branch ?? draft?.repo?.currentBranch, worktree: on, for: id)
                picker?.refresh()
            }
            if let failure {
                Text(failure).font(.ui(.callout)).foregroundStyle(.textSecondary).padding(theme.spacing.ml)
                Spacer(minLength: 0)
            } else if let picker {
                PickerView(model: picker, onClose: close)
            } else {
                ProgressView().controlSize(.small).frame(maxHeight: .infinity)
            }
        }
        .frame(width: 340, height: 320)
        .task {
            worktree = model.drafts[id]?.worktree ?? false
            guard let repo = model.drafts[id]?.repo else { return }
            do {
                let branches = try await repo.branches()
                picker = PickerModel(placeholder: "Search branches", source: { entries(branches) }, recency: { [:] }) { entry in
                    close()
                    model.drafts.setBranch(entry.id, worktree: model.drafts[id]?.worktree ?? false, for: id)
                }
            } catch {
                failure = "Couldn't list branches: \(error)"
            }
        }
    }

    @MainActor private func entries(_ branches: [String]) -> [PickerEntry] {
        let draft = model.drafts[id]
        let head = draft?.repo?.currentBranch
        let chosen = draft?.branch ?? head
        return branches.map { name in
            PickerEntry(id: name, title: name, detail: name == head ? "checked out" : nil,
                        symbol: "arrow.triangle.branch", keywords: name, chosen: name == chosen)
        }
    }
}

/// The composer's mic (ADR 0062), left of Send. Click to start and click again to stop, or hold it while
/// speaking and let go. The text lands in the composer, never sent by itself.
struct MicButton: View {
    @Environment(\.theme) private var theme
    let dictation: DictationModel
    @State private var pressedAt: Date?
    @State private var hovering = false

    var body: some View {
        ZStack {
            switch dictation.phase {
            case .idle:
                Image(systemName: "mic")
            case .recording:
                Image(systemName: "mic.fill").foregroundStyle(.red)
                    .background(Circle().fill(Color.red.opacity(0.18)).scaleEffect(1 + CGFloat(dictation.level) * 0.9))
            case .transcribing:
                ProgressView().controlSize(.small)
            case .downloading(let p):
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
            }
        }
        .frame(width: theme.controls.composerSend - 2, height: theme.controls.composerSend - 2)  // raw: the Send button's 36 pt
        .contentShape(Circle())
        .background(Circle().fill(Color.primary.opacity(hovering && dictation.phase == .idle ? Wash.hover : 0)))
        .onHover { hovering = $0 }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard pressedAt == nil else { return }
                pressedAt = .now
                if dictation.phase == .idle { dictation.toggle() }
                else if dictation.phase == .recording { pressedAt = .distantPast }  // a tap that stops
            }
            .onEnded { _ in
                defer { pressedAt = nil }
                guard let at = pressedAt else { return }
                // Held (push-to-talk) or a second tap: stop. A quick first tap keeps recording.
                if at == .distantPast || Date.now.timeIntervalSince(at) > 0.5 { dictation.toggle() }
            })
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(dictation.phase == .recording ? "Stop dictation" : "Dictate")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { dictation.toggle() }
    }

    private var help: String {
        switch dictation.phase {
        case .idle: "Dictate: click to start and again to stop, or hold while speaking"
        case .recording: "Listening… click to stop"
        case .transcribing: "Writing it down…"
        case .downloading(let p): "Downloading the speech model: \(Int(p * 100))%"
        }
    }
}

/// Images waiting to go with the next message, as thumbnails above the field (ADR 0170).
private struct ImageAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let images = model.composer.images(of: model.selectedSessionID)
        if !images.isEmpty {
            PromptImageStrip(images: images, alignment: .leading) { image in
                if let id = model.selectedSessionID { model.composer.removeImage(image.id, for: id) }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, theme.spacing.s)
                .transition(.opacity)
        }
    }
}

/// The `!` commands that will go with the next message, as small pills above the text bar (ADR 0068).
private struct ShellAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let attached = model.shellCommands.attached(to: model.selectedSessionID)
        if !attached.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: theme.spacing.s) {
                    ForEach(attached) { shell in
                        HStack(spacing: theme.spacing.xs) {
                            Image(systemName: shell.run.failed ? "xmark.octagon.fill" : "terminal")
                                .foregroundStyle(shell.run.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.textSecondary))
                            Text(shell.command).font(.uiMono(size: theme.type.uiCaption)).lineLimit(1)
                                .frame(maxWidth: 220, alignment: .leading)
                            RemoveButton(help: "Don't send this output", accessibilityLabel: "Remove \(shell.command)") {
                                model.shellCommands.remove(shell.id)
                            }
                        }
                        .font(.ui(.caption))
                        .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
                        .background(Color.primary.opacity(0.08), in: Capsule(style: .continuous))
                    }
                    Text("goes with your next message").font(.ui(.caption)).foregroundStyle(.textTertiary).fixedSize()
                }
                .padding(.horizontal, theme.spacing.s)
            }
            .transition(.opacity)
        }
    }
}

/// Quotes from replies waiting to go with the next message (ADR 0110).
private struct QuoteAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let quotes = model.composer.quotes(of: model.selectedSessionID)
        let excerpts = model.composer.excerpts(of: model.selectedSessionID)
        if !quotes.isEmpty || !excerpts.isEmpty {
            VStack(spacing: theme.spacing.xs) {
                ForEach(quotes.indices, id: \.self) { i in
                    QuoteChip(text: quotes[i]) {
                        if let id = model.selectedSessionID { model.composer.removeQuote(at: i, for: id) }
                    }
                }
                // Code attached as context (ADR 0117).
                ForEach(excerpts) { excerpt in
                    QuoteChip(text: excerpt.text,
                              place: (excerpt.path as NSString).lastPathComponent + ":" + CommentLines.short(excerpt.line, excerpt.lastLine),
                              show: { model.showCode(excerpt.path, line: excerpt.line) }) {
                        if let id = model.selectedSessionID { model.composer.removeExcerpt(excerpt.id, for: id) }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

/// Comments on lines in the Files panel waiting to go with the next message (ADR 0114).
private struct CommentAttachments: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let comments = model.composer.comments(of: model.selectedSessionID)
        if !comments.isEmpty {
            VStack(spacing: theme.spacing.xs) {
                ForEach(comments) { comment in
                    CommentChip(comment: comment, show: { model.showCode(comment.path, line: comment.line) },
                                remove: { if let id = model.selectedSessionID { model.composer.removeComment(comment.id, for: id) } })
                }
            }
            .transition(.opacity)
        }
    }
}

/// A waiting code comment: where (file and line), the comment, × to drop it. Clicking it shows the line.
private struct CommentChip: View {
    let comment: CodeComment
    let show: () -> Void
    let remove: () -> Void
    @Environment(\.theme) private var theme

    private var place: String {
        (comment.path as NSString).lastPathComponent + ":" + CommentLines.short(comment.line, comment.lastLine)
    }
    private var oneLine: String { comment.text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            Image(systemName: "text.bubble").foregroundStyle(.textSecondary)
            Text(place).font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textSecondary).lineLimit(1).fixedSize()
            Text(oneLine).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            RemoveButton(help: "Don't send this comment", accessibilityLabel: "Remove comment", action: remove)
        }
        .font(.ui(.callout))
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: show)
        .help(comment.path + ", " + CommentLines.label(comment.line, comment.lastLine).lowercased())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Comment on " + place + ": " + comment.text)
    }
}

/// While a proposed plan waits and the Plan view isn't showing, a link to it (ADR 0072). The mode itself shows
/// under the field (ADR 0103).
private struct OpenPlanLink: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.selectedSessionID, model.plans.isPlanMode(id), model.plans.pending(in: model.selectedSessionID) != nil, !model.plans.isShown {
            Button(action: model.plans.show) { Label("Open plan", systemImage: "list.bullet.clipboard") }
                .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(Color(nsColor: .linkColor))
                .accessibilityAddTraits(.isLink)
                .padding(.horizontal, theme.spacing.s)
                .transition(.opacity)
        }
    }
}

/// The composer field's three parts (attach, text, trailing buttons): one row, or with `multiline` the text
/// on its own row above the buttons (attach leading, the rest trailing).
struct ComposerFieldLayout: Layout {
    var multiline: Bool
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        guard subviews.count == 3 else { return CGSize(width: width, height: 0) }
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if multiline {
            let text = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: width, height: text.height + spacing + max(lead.height, trail.height))
        }
        let textWidth = max(0, width - lead.width - trail.width - spacing * 2)
        let text = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
        return CGSize(width: width, height: max(text.height, lead.height, trail.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if multiline {
            let text = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: text.height))
            let rowY = bounds.minY + text.height + spacing
            let rowH = max(lead.height, trail.height)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: rowY + (rowH - lead.height) / 2), proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: bounds.maxX - trail.width, y: rowY + (rowH - trail.height) / 2), proposal: .unspecified)
            return
        }
        let textWidth = max(0, bounds.width - lead.width - trail.width - spacing * 2)
        let text = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
        // Buttons stay at the bottom as the text grows upward.
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - lead.height), proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.minX + lead.width + spacing, y: bounds.maxY - text.height),
                          proposal: ProposedViewSize(width: textWidth, height: text.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX - trail.width, y: bounds.maxY - trail.height), proposal: .unspecified)
    }
}

/// The first thing the Session waits for, an approval, a question or a plan, above the composer (ADR 0092): opaque, so the transcript scrolling
/// under it can't show through, and in the same place every time, so answering moves nothing in the transcript.
private struct WaitingCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    /// Nil for a plan from before the app was started.
    let runtime: SessionRuntime?
    let waiting: SessionRuntime.Waiting
    /// The nested Session that asks, when it isn't the one shown (ADR 0206).
    var from: (title: String, open: () -> Void)? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
        card
            .background(shape.fill(theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor)))
            .shadow(color: .black.opacity(theme.isDarkInk ? 0.4 : 0.12), radius: 16, y: 6)
    }

    @ViewBuilder private var card: some View {
        switch waiting {
        case .request(let request):
            ApprovalCardView(request: request, agent: model.agentName(id),
                             reason: runtime?.inFlight.last(where: { !$0.text.isEmpty })?.text ?? request.description,
                             respond: { decision in if let runtime { Task { await model.prompts.respond(request, decision, in: runtime) } } }, from: from)
        case .plan(let plan):
            ProposedPlanCard(plan: plan, agent: model.agentName(id), choices: model.plans.choices(in: id), actions: PlanCardActions(
                open: { model.plans.show() },
                commentCount: { model.plans.comments(on: plan, in: id).count },
                answer: { answer in Task { await model.plans.answer(answer, to: plan, in: id) } }), from: from)
        }
    }
}


/// Where the composer sits: the Session's in the readable column over a fade, the floating one as wide as it's given.
private struct ComposerPlace: ViewModifier {
    let floating: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if floating {
            content
        } else {
            content
                // The transcript fades out behind the composer instead of running under the controls (ADR 0103): the
                // panel's color, from clear at the top of the fade to solid at the field, across the column and its
                // margins, down to the panel's edge. Not hit-testable, so the transcript above stays clickable.
                .background {
                    ComposerFade(height: theme.spacing.xl)
                        .padding(.horizontal, -theme.spacing.xl)
                        .padding(.top, -theme.spacing.xl)
                        .padding(.bottom, -theme.spacing.s)
                        .allowsHitTesting(false)
                }
                .readableColumn(theme)
                // The controls under the field sit centered between the field and the panel's edge (ADR 0103).
                .padding(.bottom, theme.spacing.s)
                // Room for the fade, counted in the composer's height so a transcript at its end ends above it.
                .padding(.top, theme.spacing.xl)
        }
    }
}

/// The field's own surface; the floating composer's is around all of it.
private struct ComposerFieldSurface: ViewModifier {
    let floating: Bool
    let radius: CGFloat
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        // An opaque field with a hairline edge, the largest rounded shape (ADRs 0092, 0100).
        if floating { content } else { content.fieldSurface(theme, radius: radius) }
    }
}

/// Behind the composer: the content panel's color, fading in over `height` at the top, then solid.
private struct ComposerFade: View {
    let height: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        let panel = theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor)
        VStack(spacing: 0) {
            LinearGradient(colors: [panel.opacity(0), panel.opacity(0.85), panel], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
            panel
        }
    }
}
