import AppCore
import Layouts
import ReadModel
import SwiftUI

/// One transcript row. Prose at full weight; tool runs as one quiet line until expanded; errors expanded and
/// marked with color and an icon (never color alone).
struct TranscriptRowView: View {
    let row: TranscriptRow
    let content: RowContent
    let expanded: Bool
    /// Step results the user opened, keyed by step index.
    let openSteps: Set<Int>
    let toggle: () -> Void
    let toggleStep: (Int) -> Void
    /// Opens a changed file in the Changes view.
    var openChange: (String) -> Void = { _ in }
    /// The hover action bar under replies and prompts (ADR 0059). Nil in previews (Session search) and tail rows.
    var actions: RowActions? = nil
    /// The prompt is being edited in place.
    var editing: Binding<String>? = nil
    var hover: HoverState? = nil
    /// A visual's reported height, and where it reports it (ADR 0053).
    var visualHeight: CGFloat? = nil
    var onVisualHeight: (CGFloat) -> Void = { _ in }
    /// A visual's `sendPrompt()`: the text goes into the composer, not straight to Claude.
    var sendPrompt: (String) -> Void = { _ in }
    /// Runs a shell card's command again (ADR 0070). Nil in previews.
    var rerunShell: ((String) -> Void)? = nil
    /// Side chats that branched after this row (ADR 0074), the one open in the panel, and how to open one.
    var sideChats: [SideChatItem] = []
    var openSideChatID: SessionID? = nil
    var openSideChat: (SessionID) -> Void = { _ in }
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        if sideChats.isEmpty {
            rowBody
        } else {
            VStack(spacing: 0) {
                rowBody
                SideChatMarkerView(items: sideChats, open: openSideChatID, action: openSideChat)
            }
        }
    }

    private var rowBody: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            switch content {
            case .prompt(let full, _):
                // `!` commands sent with the prompt show as shell cards above it (ADR 0068).
                let (runs, text) = ShellBlocks.split(full)
                VStack(alignment: .trailing, spacing: theme.spacing.xs) {
                    ForEach(runs.indices, id: \.self) { i in
                        ShellRunView(run: runs[i], expanded: expanded, toggle: toggle,
                                     onRerun: runs[i].command.isEmpty ? nil : rerunShell.map { f in { f(runs[i].command) } })
                    }
                    if let editing, let actions {
                        PromptEditor(text: editing, cancel: actions.cancelEdit, send: actions.sendEdit)
                    } else if !text.isEmpty {
                        PromptBubble(text: text)
                        if let actions { PromptActionBar(actions: actions, visible: hovering && !actions.placeholder) }
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .modifier(PromptAccessibilityActions(actions: actions))

            case .assistant(let blocks, let thinking, let unsupported):
                VStack(alignment: .leading, spacing: theme.type.blockSpacing) {
                    if let thinking {
                        Disclosure(title: "Thinking", systemImage: "brain", expanded: expanded, toggle: toggle) {
                            Text(thinking).font(.reply(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    switch ReplyRenderer.current {
                    case .appKit: ReplyTextView(blocks: blocks)
                    case .swiftUI: MarkdownView(blocks: blocks)
                    }
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.ui(.caption)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case .toolRun(let summary, let steps, let hasError):
                let onlyThinking = steps.allSatisfy { !$0.isToolCall && $0.name == "Thinking" }
                Disclosure(title: summary, systemImage: hasError ? "exclamationmark.triangle.fill" : onlyThinking ? "brain" : "hammer",
                           tint: hasError ? .red : .secondary, expanded: expanded || hasError, toggle: hasError ? {} : toggle) {
                    VStack(alignment: .leading, spacing: theme.spacing.m) {
                        ForEach(steps.indices, id: \.self) { i in
                            StepView(step: steps[i], open: openSteps.contains(i) != steps[i].isError, openChange: openChange) { toggleStep(i) }
                        }
                    }
                    .padding(theme.spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: theme.radius.medium, tint: hasError ? .red : nil, opacity: 0.04)
                }

            case .compaction(let trigger, let preTokens):
                HStack(spacing: theme.spacing.s) {
                    VStack { Divider() }
                    Label(compactionLabel(trigger, preTokens), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.ui(.caption)).foregroundStyle(.secondary).fixedSize()
                    VStack { Divider() }
                }
                .accessibilityElement(children: .combine)

            case .stopped:
                Label("Stopped", systemImage: "stop.circle")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("You stopped this turn.")
                    .accessibilityLabel("You stopped this turn")

            case .compactSummary(let text):
                Disclosure(title: "Summary of the earlier conversation", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) {
                    Text(text).font(.reply(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: theme.spacing.xs) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.ui(.caption))
                    Text(raw).font(.uiMono(.caption)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                }

            case .visual(let title, let code):
                VisualRow(title: title, code: code, reportedHeight: visualHeight, onHeight: onVisualHeight, sendPrompt: sendPrompt)

            case .shell(let runs):
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    ForEach(runs.indices, id: \.self) { i in
                        ShellRunView(run: runs[i], expanded: expanded, toggle: toggle,
                                     onRerun: runs[i].command.isEmpty ? nil : rerunShell.map { f in { f(runs[i].command) } })
                    }
                }

            case .taskList(let list, let isLatest):
                TaskListView(list: list, isLatest: isLatest, expanded: expanded, toggle: toggle)

            case .missing:
                Text("This line couldn't be read.").font(.ui(.caption)).foregroundStyle(.secondary)
            }
            if let actions, case .reply(_, true) = actions.kind {
                ReplyActionBar(actions: actions, visible: replyHovered && !actions.placeholder)
            }
        }
        .modifier(ReplyHover(actions: actions, hover: hover))
        // Desktop-like rhythm: replies and step groups 8 pt apart each side, a new prompt 28 pt below the turn.
        .padding(.top, isPrompt ? theme.spacing.l + theme.spacing.s : theme.spacing.s)
        .padding(.bottom, theme.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isPrompt: Bool { if case .prompt = content { true } else { false } }

    private var replyHovered: Bool {
        guard let hover, let actions, case .reply(let group, _) = actions.kind else { return false }
        return hover.contains(group)
    }

    private func compactionLabel(_ trigger: String?, _ preTokens: Int?) -> String {
        var parts = ["Conversation compacted"]
        if let trigger { parts.append(trigger) }
        if let preTokens { parts.append("\(preTokens / 1000)k tokens before") }
        return parts.joined(separator: " · ")
    }
}

/// A row that opens space for its content on demand.
struct Disclosure<Content: View>: View {
    var title: String
    var systemImage: String
    var tint: Color = .secondary
    var expanded: Bool
    var toggle: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Button(action: toggle) {
                // A pill with the symbol in a filled circle (ADR 0092): quiet, but findable as a control.
                HStack(spacing: theme.spacing.s) {
                    Image(systemName: systemImage)
                        .font(.ui(size: theme.type.uiCaption, weight: .semibold))
                        .foregroundStyle(tint == .secondary ? AnyShapeStyle(theme.palette.onAccentColor) : AnyShapeStyle(.white))
                        .frame(width: theme.controls.icon - 2, height: theme.controls.icon - 2)
                        .background(Circle().fill(tint == .secondary ? AnyShapeStyle(.tint) : AnyShapeStyle(tint)))
                    Text(title).foregroundStyle(tint == .secondary ? .secondary : tint).lineLimit(1)
                    Image(systemName: "chevron.right").font(.ui(.caption2).weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.ui(size: theme.type.secondary - 1))
                .padding(.leading, theme.spacing.xs).padding(.trailing, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                .background(Capsule(style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0.045)))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            if expanded { content().padding(.top, theme.spacing.xxs) }
        }
    }
}

/// One tool call: its name and key input; the result is laid out only when expanded.
struct StepView: View {
    let step: RowContent.StepContent
    /// Errors start open; a toggle flips that.
    let open: Bool
    var openChange: (String) -> Void = { _ in }
    let toggle: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                Text(step.name).font(.ui(size: theme.type.secondary, weight: .medium))
                Text(step.detail).font(step.isToolCall ? .uiMono(size: theme.type.code - 1) : .ui(size: theme.type.secondary))
                    .foregroundStyle(.secondary).lineLimit(2)
                if step.isError { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed") }
                if let stop = step.stop {
                    Label(stop == .stopped ? "Stopped" : "Declined", systemImage: stop == .stopped ? "stop.circle" : "hand.raised")
                        .font(.ui(.caption)).foregroundStyle(.secondary).fixedSize()
                        .help(stop == .stopped ? "You stopped it while it ran. It may have run in part."
                                               : "Refused before it ran.")
                }
                Spacer(minLength: 0)
                if let file = step.changedFile, !step.isError {
                    Button("Show diff") { openChange(file) }
                        .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.tint)
                }
                if step.result != nil {
                    Button(step.isToolCall ? (open ? "Hide result" : "Show result") : (open ? "Hide" : "Show"), action: toggle)
                        .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.secondary)
                }
            }
            if open, let result = step.result {
                Text(result)
                    .font(step.isToolCall ? .uiMono(size: theme.type.code - 1) : .ui(size: theme.type.secondary))
                    .lineSpacing(step.isToolCall ? 2 : 4)
                    .foregroundStyle(step.isError ? .red : .secondary)
                    .lineLimit(40)
                    .textSelection(.enabled)
                    .padding(theme.spacing.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: theme.radius.small, opacity: 0.05)
            }
        }
    }
}

/// Your prompt: a wash bubble on the trailing side, at most 85% of the column (visual-design.md).
struct PromptBubble: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 72)  // keeps the bubble at most ~85% of the readable column
            Text(text)
                .font(.reply(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.ml + theme.spacing.xxs).padding(.vertical, theme.spacing.m)
                // Rounded but for a small corner toward the speaker's side (ADR 0092).
                .background(PromptBubble.shape(theme).fill(Color.primary.opacity(0.08)))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
    }
}

extension PromptBubble {
    static func shape(_ theme: Theme) -> UnevenRoundedRectangle {
        let r = theme.radius.bubble + theme.spacing.xs
        return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: theme.radius.small,
                                      topTrailingRadius: r, style: .continuous)
    }
}

// MARK: - Action bars (ADR 0059)

/// What the hover bar under a reply or a prompt can do. Built by the transcript table per row.
struct RowActions {
    enum Kind {
        /// A row of the reply group ending at `group`'s last row; `showsBar` on that last row only.
        case reply(group: ByteOffset, showsBar: Bool)
        case prompt
    }
    var kind: Kind
    var timestamp: Date?
    var copy: () -> Void
    var fork: () -> Void
    /// Nil when the prompt can't be rewound (the first one: nothing to continue from).
    var rewind: (() -> Void)? = nil
    var edit: (() -> Void)? = nil
    var cancelEdit: () -> Void = {}
    var sendEdit: () -> Void = {}
    /// Only the bar's room, never shown: a row still streaming in or being sent keeps the height of the row
    /// that replaces it.
    var placeholder = false
}

/// Every row of a reply group reports hover for the group, so the bar under its last row shows wherever the
/// pointer is in the reply.
private struct ReplyHover: ViewModifier {
    let actions: RowActions?
    let hover: HoverState?

    func body(content: Content) -> some View {
        if let hover, let actions, case .reply(let group, _) = actions.kind {
            content
                .contentShape(Rectangle())
                .onHover { hover.set(group, $0) }
                .modifier(ReplyAccessibilityActions(actions: actions))
        } else {
            content
        }
    }
}

private struct ReplyAccessibilityActions: ViewModifier {
    let actions: RowActions
    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "Copy reply") { actions.copy() }
            .accessibilityAction(named: "Fork from here") { actions.fork() }
    }
}

private struct PromptAccessibilityActions: ViewModifier {
    let actions: RowActions?
    func body(content: Content) -> some View {
        if let actions {
            content
                .accessibilityAction(named: "Copy message") { actions.copy() }
                .accessibilityAction(named: "Fork from before this message") { actions.fork() }
                .accessibilityAction(named: "Rewind to before this message") { actions.rewind?() }
                .accessibilityAction(named: "Edit message") { actions.edit?() }
        } else {
            content
        }
    }
}


private struct BarTime: View {
    let date: Date?
    var body: some View {
        if let date {
            Text(date, format: .relative(presentation: .named))
                .font(.ui(.caption)).foregroundStyle(.tertiary)
                .help(date.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

/// Under a reply: Copy, Fork from here, and when it was written. It takes its space whether shown or not, so
/// hovering never moves the transcript; it fades in (no motion) and stays in the hierarchy, so a click whose
/// mouse-down briefly ends the hover isn't lost.
private struct ReplyActionBar: View {
    @Environment(\.theme) private var theme
    let actions: RowActions
    let visible: Bool

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            IconButton(systemImage: "doc.on.doc", help: "Copy reply", action: actions.copy)
            IconButton(systemImage: "arrow.triangle.branch", help: "Fork from here: a new Session that keeps the conversation up to this reply", action: actions.fork)
            BarTime(date: actions.timestamp).padding(.leading, theme.spacing.s)
        }
        .padding(.leading, -theme.spacing.xs)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }
}

/// Under your message, trailing: when you sent it, Fork, Rewind, Edit, Copy (the desktop app's order).
private struct PromptActionBar: View {
    @Environment(\.theme) private var theme
    let actions: RowActions
    let visible: Bool

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            BarTime(date: actions.timestamp).padding(.trailing, theme.spacing.s)
            IconButton(systemImage: "arrow.triangle.branch", help: "Fork: a new Session with the conversation before this message", action: actions.fork)
            if let rewind = actions.rewind {
                IconButton(systemImage: "arrow.counterclockwise", help: "Rewind to before this message", action: rewind)
            }
            if let edit = actions.edit {
                IconButton(systemImage: "pencil", help: "Edit this message and send it again", action: edit)
            }
            IconButton(systemImage: "doc.on.doc", help: "Copy message", action: actions.copy)
        }
        .padding(.trailing, -theme.spacing.xs)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }
}

/// Editing a sent message in place: the bubble becomes a text field. Send rewinds the conversation to before
/// the message and sends the new text (ADR 0059). Esc cancels.
private struct PromptEditor: View {
    @Binding var text: String
    let cancel: () -> Void
    let send: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: theme.spacing.s) {
            TextField("Message", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.reply(size: theme.type.prose))
                .lineLimit(1...14)
                .focused($focused)
                .onSubmit(send)
                .onExitCommand(perform: cancel)
            HStack(spacing: theme.spacing.s) {
                Text("The conversation after this message is set aside.")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).controlSize(.small)
                Button("Send", action: send)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .wash(radius: theme.radius.bubble, opacity: 0.08)
        .padding(.leading, 72)  // raw: the editor starts where a long prompt bubble does
        .onAppear { focused = true }
    }
}
