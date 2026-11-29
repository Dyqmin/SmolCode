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
        VStack(alignment: .leading, spacing: 6) {
            switch content {
            case .prompt(let full, _):
                // `!` commands sent with the prompt show as shell cards above it (ADR 0068).
                let (runs, text) = ShellBlocks.split(full)
                VStack(alignment: .trailing, spacing: 4) {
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
                            Text(thinking).font(.system(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MarkdownView(blocks: blocks)
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case .toolRun(let summary, let steps, let hasError):
                let onlyThinking = steps.allSatisfy { !$0.isToolCall && $0.name == "Thinking" }
                Disclosure(title: summary, systemImage: hasError ? "exclamationmark.triangle.fill" : onlyThinking ? "brain" : "hammer",
                           tint: hasError ? .red : .secondary, expanded: expanded || hasError, toggle: hasError ? {} : toggle) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(steps.indices, id: \.self) { i in
                            StepView(step: steps[i], open: openSteps.contains(i) != steps[i].isError, openChange: openChange) { toggleStep(i) }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: 10, tint: hasError ? .red : nil, opacity: 0.04)
                }

            case .compaction(let trigger, let preTokens):
                HStack(spacing: 8) {
                    VStack { Divider() }
                    Label(compactionLabel(trigger, preTokens), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                    VStack { Divider() }
                }
                .accessibilityElement(children: .combine)

            case .compactSummary(let text):
                Disclosure(title: "Summary of the earlier conversation", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) {
                    Text(text).font(.system(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.caption)
                    Text(raw).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                }

            case .visual(let title, let code):
                VisualRow(title: title, code: code, reportedHeight: visualHeight, onHeight: onVisualHeight, sendPrompt: sendPrompt)

            case .shell(let runs):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(runs.indices, id: \.self) { i in
                        ShellRunView(run: runs[i], expanded: expanded, toggle: toggle,
                                     onRerun: runs[i].command.isEmpty ? nil : rerunShell.map { f in { f(runs[i].command) } })
                    }
                }

            case .missing:
                Text("This line couldn't be read.").font(.caption).foregroundStyle(.secondary)
            }
            if let actions, case .reply(_, true) = actions.kind {
                ReplyActionBar(actions: actions, visible: replyHovered && !actions.placeholder)
            }
        }
        .modifier(ReplyHover(actions: actions, hover: hover))
        // Desktop-like rhythm: replies and step groups 8 pt apart each side, a new prompt 28 pt below the turn.
        .padding(.top, isPrompt ? 28 : 8)
        .padding(.bottom, 8)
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
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage).foregroundStyle(tint).frame(width: 16)
                    Text(title).foregroundStyle(tint == .secondary ? .secondary : tint).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.system(size: theme.type.secondary))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.leading, -6)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            if expanded { content().padding(.top, 2) }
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(step.name).font(.system(size: theme.type.secondary, weight: .medium))
                Text(step.detail).font(step.isToolCall ? .system(size: theme.type.code - 1, design: .monospaced) : .system(size: theme.type.secondary))
                    .foregroundStyle(.secondary).lineLimit(2)
                if step.isError { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed") }
                Spacer(minLength: 0)
                if let file = step.changedFile, !step.isError {
                    Button("Show diff") { openChange(file) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.tint)
                }
                if step.result != nil {
                    Button(step.isToolCall ? (open ? "Hide result" : "Show result") : (open ? "Hide" : "Show"), action: toggle)
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
            }
            if open, let result = step.result {
                Text(result)
                    .font(step.isToolCall ? .system(size: theme.type.code - 1, design: .monospaced) : .system(size: theme.type.secondary))
                    .lineSpacing(step.isToolCall ? 2 : 4)
                    .foregroundStyle(step.isError ? .red : .secondary)
                    .lineLimit(40)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: 6, opacity: 0.05)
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
                .font(.system(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .wash(radius: 16, opacity: 0.08)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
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

/// One quiet icon button of an action bar.
private struct ActionIcon: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .accessibilityHidden(true)  // VoiceOver uses the row's named actions
    }
}

private struct BarTime: View {
    let date: Date?
    var body: some View {
        if let date {
            Text(date, format: .relative(presentation: .named))
                .font(.caption).foregroundStyle(.tertiary)
                .help(date.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

/// Under a reply: Copy, Fork from here, and when it was written. It takes its space whether shown or not, so
/// hovering never moves the transcript; it fades in (no motion) and stays in the hierarchy, so a click whose
/// mouse-down briefly ends the hover isn't lost.
private struct ReplyActionBar: View {
    let actions: RowActions
    let visible: Bool

    var body: some View {
        HStack(spacing: 2) {
            ActionIcon(systemImage: "doc.on.doc", help: "Copy reply", action: actions.copy)
            ActionIcon(systemImage: "arrow.triangle.branch", help: "Fork from here: a new Session that keeps the conversation up to this reply", action: actions.fork)
            BarTime(date: actions.timestamp).padding(.leading, 6)
        }
        .padding(.leading, -4)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }
}

/// Under your message, trailing: when you sent it, Fork, Rewind, Edit, Copy (the desktop app's order).
private struct PromptActionBar: View {
    let actions: RowActions
    let visible: Bool

    var body: some View {
        HStack(spacing: 2) {
            BarTime(date: actions.timestamp).padding(.trailing, 6)
            ActionIcon(systemImage: "arrow.triangle.branch", help: "Fork: a new Session with the conversation before this message", action: actions.fork)
            if let rewind = actions.rewind {
                ActionIcon(systemImage: "arrow.counterclockwise", help: "Rewind to before this message", action: rewind)
            }
            if let edit = actions.edit {
                ActionIcon(systemImage: "pencil", help: "Edit this message and send it again", action: edit)
            }
            ActionIcon(systemImage: "doc.on.doc", help: "Copy message", action: actions.copy)
        }
        .padding(.trailing, -4)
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
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Message", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: theme.type.prose))
                .lineLimit(1...14)
                .focused($focused)
                .onSubmit(send)
                .onExitCommand(perform: cancel)
            HStack(spacing: 8) {
                Text("The conversation after this message is set aside.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).controlSize(.small)
                Button("Send", action: send)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .wash(radius: 16, opacity: 0.08)
        .padding(.leading, 72)
        .onAppear { focused = true }
    }
}
