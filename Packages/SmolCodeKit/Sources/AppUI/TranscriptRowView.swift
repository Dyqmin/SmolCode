import AppCore
import Layouts
import ReadModel
import Runners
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
    /// A next step card's answer (ADR 0143): sent straight to Claude. Nil in previews.
    var answer: ((String) -> Void)? = nil
    /// Closes a next step card. Nil in previews.
    var dismiss: (() -> Void)? = nil
    /// Runs a shell card's command again (ADR 0068). Nil in previews.
    var rerunShell: ((String) -> Void)? = nil
    /// Goals that came to rest after this row (ADR 0226).
    var goals: [GoalOutcome] = []
    /// Side chats that branched after this row (ADR 0074), the one open in the panel, and how to open one.
    var sideChats: [SideChatItem] = []
    var openSideChatID: SessionID? = nil
    var openSideChat: (SessionID) -> Void = { _ in }
    /// A fork's "Forked from" line, under the last row it copied (ADR 0176), and its link.
    var forkedFrom: ForkMarker? = nil
    var openForkParent: (SessionID) -> Void = { _ in }
    /// The step of this group still running while a turn runs (ADR 0105): the group reads as that step, with
    /// a slow shine and a timer (ADR 0155).
    var runningStep: Int? = nil
    /// The group is still being added to (ADR 0155): it ends the transcript while a turn runs and nothing streams
    /// after it, so Claude is thinking or writing its next call, which will join it. It shines without a timer.
    var working = false
    /// The files the reply changed, on its last row (ADR 0150).
    var turnChanges: [ReplyFileChange] = []
    /// A next step row that isn't the card at the transcript's end: an earlier turn's (ADR 0143).
    var isPastNextStep = false
    /// What a `start_session` call's row shows, the app it acts on, and who started this Session (ADR 0205).
    var nested: NestedCard? = nil
    var app: AppModel? = nil
    var startedFrom: ForkMarker? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        if sideChats.isEmpty, goals.isEmpty, forkedFrom == nil {
            rowBody
        } else {
            VStack(spacing: 0) {
                rowBody
                ForEach(goals, id: \.anchor) { GoalOutcomeView(outcome: $0) }
                if !sideChats.isEmpty { SideChatMarkerView(items: sideChats, open: openSideChatID, action: openSideChat) }
                if let forkedFrom { ForkMarkerView(marker: forkedFrom, open: openForkParent) }
            }
        }
    }

    private var agentName: String { app.map { $0.agentName($0.selectedSessionID) } ?? Harness.claudeCode.agentName }

    private var rowBody: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            switch content {
            case .prompt(let full, let timestamp, let images):
                // `!` commands sent with the prompt show as shell cards above it (ADR 0068).
                let (runs, text) = ShellBlocks.split(full)
                VStack(alignment: .trailing, spacing: theme.spacing.xs) {
                    ForEach(runs.indices, id: \.self) { i in
                        ShellRunView(run: runs[i], expanded: expanded, toggle: toggle,
                                     onRerun: runs[i].command.isEmpty ? nil : rerunShell.map { f in { f(runs[i].command) } })
                            .ownedByRow()
                    }
                    // Images above the bubble, like the desktop app (ADR 0170).
                    if !images.isEmpty {
                        PromptImageStrip(images: images).ownedByRow().padding(.leading, 72)  // raw: the bubble's 72 pt lead
                    }
                    if let editing, let actions {
                        PromptEditor(text: editing, hasImages: !images.isEmpty, commands: app?.runtime(for: app?.selectedSessionID)?.runningCommands ?? [], cancel: actions.cancelEdit, send: actions.sendEdit)
                            .ownedByRow()
                    } else if !text.isEmpty || !images.isEmpty {
                        if let brief = NestedBrief(text) {
                            NestedBriefView(brief: brief, timestamp: timestamp, parent: startedFrom, openParent: openForkParent, agent: agentName,
                                            expanded: expanded, toggle: toggle)
                                .ownedByRow()
                        } else if let message = NestedMessage(text) {
                            NestedMessageView(message: message, timestamp: timestamp, agent: agentName).ownedByRow()
                        } else if !text.isEmpty { PromptBubble(text: text) }
                        if let actions { HoverBar(bar: PromptActionBar(actions: actions), visible: barHovered && !actions.placeholder) }
                    }
                }
                .modifier(PromptAccessibilityActions(actions: actions))

            case .assistant(let blocks, let thinking, let unsupported):
                VStack(alignment: .leading, spacing: theme.type.blockSpacing) {
                    if let thinking {
                        Disclosure(title: "Thinking", systemImage: "brain", expanded: expanded, toggle: toggle) {
                            Text(thinking).font(.reply(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    switch ReplyRenderer.current {
                    case .appKit: ReplyTextView(blocks: blocks)
                    case .swiftUI: MarkdownView(blocks: blocks).ownedByRow()
                    }
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case .toolRun(let summary, let steps, let hasError):
                let onlyThinking = steps.allSatisfy { !$0.isToolCall && $0.name == "Thinking" }
                let running = runningStep.flatMap { steps.indices.contains($0) ? steps[$0] : nil }
                // "Switch to master" reads "Switching to master" while it runs (ADR 0106).
                Disclosure(title: running.map { r in r.activity.map { ActivityPhrase.forms($0)?.running ?? $0 } ?? Self.withoutEllipsis(summary) } ?? summary,
                           systemImage: hasError ? "exclamationmark.triangle.fill" : onlyThinking ? "brain" : "hammer",
                           tint: hasError ? .red : .secondary, expanded: expanded || hasError, toggle: hasError ? {} : toggle,
                           running: running != nil || working, since: running?.startedAt,
                           badge: running == nil ? Self.badge(steps) : nil, diff: Self.diff(steps)) {
                    VStack(alignment: .leading, spacing: theme.spacing.m) {
                        ForEach(steps.indices, id: \.self) { i in
                            StepView(step: steps[i], open: openSteps.contains(i) != steps[i].isError, openChange: openChange) { toggleStep(i) }
                        }
                    }
                    .ownedByRow()
                    .padding(theme.spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: theme.radius.medium, tint: hasError ? .red : nil, opacity: 0.04)
                }

            case .goalTurn(let text):
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    Hairline()
                    if let text { Text(text).font(.ui(.caption)).foregroundStyle(.textTertiary).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(text ?? "The goal goes on")

            case .compaction(let trigger, let preTokens):
                HStack(spacing: theme.spacing.s) {
                    Hairline()
                    Label(compactionLabel(trigger, preTokens), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize()
                    Hairline()
                }
                .accessibilityElement(children: .combine)

            case .commandOutput(let text):
                // Under the command's prompt, on the right with it: what the command printed, quiet.
                Text(text)
                    .font(.reply(size: theme.type.secondary)).foregroundStyle(.textSecondary)
                    .lineLimit(expanded ? nil : 4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .onTapGesture(perform: toggle)
                    .accessibilityLabel("Command output: \(text)")

            case .stopped:
                Label("Stopped", systemImage: "stop.circle")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help("You stopped this turn.")
                    .accessibilityLabel("You stopped this turn")

            case .compactSummary(let text):
                Disclosure(title: "Summary of the earlier conversation", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) {
                    Text(text).font(.reply(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.textSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: theme.spacing.xs) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.ui(.caption))
                    Text(raw).font(.uiMono(.caption)).foregroundStyle(.textSecondary).lineLimit(6).textSelection(.enabled)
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

            case .taskList(let list):
                TaskListView(list: list)

            case .question(let items, let answered):
                AnsweredQuestionsView(items: items, answered: answered)

            case .nextStep(let step) where isPastNextStep:
                // An earlier turn's next step (ADR 0143): its question, opening to the recap and the answers offered.
                Disclosure(title: step.question ?? "Recap", systemImage: "arrow.turn.down.right", expanded: expanded, toggle: toggle) {
                    PastNextStepView(step: step)
                }

            case .nextStep(let step):
                NextStepCard(step: step, answer: answer, dismiss: dismiss)

            case .nestedSession(let title):
                NestedSessionRow(card: nested, title: title, model: app)

            case .missing:
                Text("This line couldn't be read.").font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
            if !turnChanges.isEmpty {
                TurnChangesCard(changes: turnChanges, open: openChange)
            }
            if let actions, case .reply(_, true) = actions.kind {
                HoverBar(bar: ReplyActionBar(actions: actions), visible: barHovered && !actions.placeholder)
            }
        }
        .modifier(BarHover(group: barGroup, hover: hover))
        .modifier(ReplyAccessibilityActions(actions: actions))
        // Desktop-like rhythm: replies and step groups 8 pt apart each side, a new prompt 28 pt below the turn.
        .padding(.top, isPrompt ? theme.spacing.l + theme.spacing.s : theme.spacing.s)
        .padding(.bottom, theme.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isPrompt: Bool { if case .prompt = content { true } else { false } }

    /// A group's failures and auto mode refusals (ADR 0151): "Failed" / "Blocked" for a group of one step, else
    /// "2 failed", "1 blocked".
    static func badge(_ steps: [RowContent.StepContent]) -> (text: String, isFailure: Bool)? {
        let failed = steps.filter(\.isError).count
        let blocked = steps.filter { if case .blocked? = $0.stop { true } else { false } }.count
        let single = steps.filter { $0.isToolCall }.count == 1
        if failed > 0 { return (single ? "Failed" : "\(failed) failed", true) }
        if blocked > 0 { return (single ? "Blocked" : "\(blocked) blocked", false) }
        return nil
    }

    static func diff(_ steps: [RowContent.StepContent]) -> (added: Int, removed: Int)? {
        let edits = steps.filter { $0.changedFile != nil && !$0.isError }
        guard !edits.isEmpty else { return nil }
        let added = edits.reduce(0) { $0 + $1.added }, removed = edits.reduce(0) { $0 + $1.removed }
        return added + removed > 0 ? (added, removed) : nil
    }

    /// A running group's summary without its trailing "…": the dots say it.
    static func withoutEllipsis(_ s: String) -> String { s.hasSuffix(" …") ? String(s.dropLast(2)) : s }

    /// The rows that show the action bar when the pointer is over any of them, by the last one: a reply's, or a prompt alone.
    private var barGroup: ByteOffset? {
        switch actions?.kind {
        case .reply(let group, _): group
        case .prompt: row.id
        case nil: nil
        }
    }

    private var barHovered: Bool { barGroup.map { hover?.contains($0) == true } ?? false }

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
    /// Still working (ADR 0105, 0155): the title shines slowly, followed by the time since `since`.
    var running = false
    var since: Date? = nil
    /// After the title (ADR 0151): "Failed", "2 failed", "Blocked", and the edits' lines added and removed.
    var badge: (text: String, isFailure: Bool)? = nil
    var diff: (added: Int, removed: Int)? = nil
    @ViewBuilder var content: () -> Content
    @RowHover private var hovering
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Button(action: toggle) {
                // Plain tinted text and a chevron, like the desktop app (ADR 0155): no capsule, no symbol, so a
                // running step and the finished group read the same. Errors keep their symbol (never color alone).
                HStack(spacing: theme.spacing.s) {
                    if tint != .secondary {
                        Image(systemName: systemImage).foregroundStyle(tint)
                    }
                    Text(title).foregroundStyle(tint == .secondary ? AnyShapeStyle(hovering ? .textPrimary : .textSecondary) : AnyShapeStyle(tint))
                        .lineLimit(1)
                        .overlay {
                            if running && !reduceMotion {
                                LayerShine(color: .primary).mask { Text(title).lineLimit(1) }
                            }
                        }
                    if let badge {
                        Text(badge.text).foregroundStyle(badge.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.textTertiary)).fixedSize()
                    }
                    if let diff { DiffCounts(added: diff.added, removed: diff.removed, hidesZero: true).fixedSize() }
                    if running, let since {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(Self.elapsed(context.date.timeIntervalSince(since)))
                                .monospacedDigit().foregroundStyle(.textTertiary)
                        }
                    }
                    Image(systemName: "chevron.right").font(.ui(.caption2).weight(.semibold)).foregroundStyle(.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.ui(size: theme.type.secondary))
                .padding(.vertical, theme.spacing.xxs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(running ? "Working: \(title)" : title)
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            if expanded { content().padding(.top, theme.spacing.xxs) }
        }
    }
}

extension Disclosure {
    /// "8s", "1m 44s": whole seconds, like the desktop app's running step.
    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(Int(t), 0)
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }
}

/// One tool call: its name and key input; the result is laid out only when expanded.
struct StepView: View {
    static func stopLabel(_ s: Interruption.ToolStop) -> String {
        switch s { case .stopped: "Stopped"; case .declined: "Declined"; case .blocked: "Blocked" }
    }
    static func stopSymbol(_ s: Interruption.ToolStop) -> String {
        switch s { case .stopped: "stop.circle"; case .declined: "hand.raised"; case .blocked: "shield" }
    }
    static func stopHelp(_ s: Interruption.ToolStop) -> String {
        switch s {
        case .stopped: "You stopped it while it ran. It may have run in part."
        case .declined: "Refused before it ran."
        case .blocked(let reason): "Auto mode blocked it before it ran" + (reason.map { ": \($0)." } ?? ".")
        }
    }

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
                    .foregroundStyle(.textSecondary).lineLimit(2)
                if step.isError { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed") }
                if let stop = step.stop {
                    Label(Self.stopLabel(stop), systemImage: Self.stopSymbol(stop))
                        .font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize()
                        .help(Self.stopHelp(stop))
                }
                Spacer(minLength: 0)
                if let file = step.changedFile, !step.isError {
                    Button("Show diff") { openChange(file) }
                        .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.tint)
                }
                if step.result != nil || !step.images.isEmpty {
                    Button(step.isToolCall ? (open ? "Hide result" : "Show result") : (open ? "Hide" : "Show"), action: toggle)
                        .buttonStyle(.plain).font(.ui(.caption)).foregroundStyle(.textSecondary)
                }
            }
            // Images in the result (ADR 0170), above its text.
            if open, !step.images.isEmpty {
                PromptImageStrip(images: step.images, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if open, let result = step.result, !(result.isEmpty && !step.images.isEmpty) {
                Text(result)
                    .font(step.isToolCall ? .uiMono(size: theme.type.code - 1) : .ui(size: theme.type.secondary))
                    .lineSpacing(step.isToolCall ? 2 : 4)
                    .foregroundStyle(step.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.textSecondary))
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
        // Quotes in front of the message (ADR 0110): Quote's in the bubble, a side chat's as an Excerpt above it.
        let parsed = PromptQuotes.parse(text)
        let replies = parsed.quotes.filter { $0.kind == .reply }.map(\.text)
        let excerpts = parsed.quotes.filter { $0.kind == .attach }
        // Then code comments (ADR 0114), as cards in the bubble above the message.
        let commented = PromptComments.parse(parsed.body)
        VStack(alignment: .trailing, spacing: theme.spacing.s) {
            ForEach(excerpts.indices, id: \.self) { i in
                HStack(spacing: 0) {
                    Spacer(minLength: 72)
                    ExcerptCard(text: excerpts[i].text, source: excerpts[i].source)
                }
            }
            HStack(spacing: 0) {
                Spacer(minLength: 72)  // keeps the bubble at most ~85% of the readable column
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    ForEach(replies.indices, id: \.self) { i in QuoteBar(text: replies[i]) }
                    ForEach(commented.comments.indices, id: \.self) { i in SentCommentCard(comment: commented.comments[i]).ownedByRow() }
                    // Fenced code reads as code, like the desktop app; the rest stays plain text with file mentions.
                    let parts = PromptFences.split(commented.body)
                    ForEach(parts.indices, id: \.self) { i in
                        switch parts[i] {
                        case .text(let t): PromptTextView(text: t)
                        case .code(let code):
                            Text(code)
                                .font(.replyMono(size: theme.type.code))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .ownedByRow()
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(theme.spacing.m)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .wash(radius: theme.radius.medium, opacity: 0.06)
                        }
                    }
                }
                .padding(.horizontal, theme.spacing.ml + theme.spacing.xxs).padding(.vertical, theme.spacing.m)
                // Rounded but for a small corner toward the speaker's side (ADR 0092).
                .background(PromptBubble.shape(theme).fill(Color.primary.opacity(0.08)))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.accessibilityText(parsed, commented))
    }

    static func accessibilityText(_ p: PromptQuotes, _ c: PromptComments) -> String {
        let quotes = p.quotes.map { "quoting “\($0.text)”" }
        let comments = c.comments.map { "on \(($0.path as NSString).lastPathComponent) \(CommentLines.label($0.line, $0.lastLine).lowercased()): “\($0.text)”" }
        return (["You"] + quotes + comments).joined(separator: ", ") + (c.body.isEmpty ? "" : ": " + c.body)
    }
}

/// A code comment sent in a prompt (ADR 0114): file and line, the line's code, the note. Clicking it opens the
/// file at the line in the Files panel.
struct SentCommentCard: View {
    let comment: PromptComments.Comment
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model: AppModel?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.xs) {
                Image(systemName: "text.bubble")
                Text("\((comment.path as NSString).lastPathComponent):\(CommentLines.short(comment.line, comment.lastLine))")
                    .font(.uiMono(size: theme.type.uiSmall))
            }
            .font(.ui(.caption)).foregroundStyle(.textSecondary)
            if !comment.code.isEmpty {
                Text(comment.code.trimmingCharacters(in: .whitespaces))
                    .font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                    .lineLimit(3).truncationMode(.tail)
            }
            Text(comment.text)
                .font(.reply(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
            .fill(Color.primary.opacity(hovering ? 0.08 : 0.05)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 && model != nil }
        .onTapGesture { model?.showCode(comment.path, line: comment.line) }
        .help(comment.path + ", " + CommentLines.label(comment.line, comment.lastLine).lowercased())
    }
}

/// A quote in a prompt or the composer: a thin bar, then the quoted text, secondary (ADR 0110).
struct QuoteBar: View {
    let text: String
    var lineLimit: Int? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: theme.spacing.s) {
            RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Color.secondary.opacity(0.5)).frame(width: 2)
            Text(text)
                .font(.reply(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .foregroundStyle(.textSecondary)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The text a side chat question was asked about, above it, like the desktop app's "Excerpt" card.
struct ExcerptCard: View {
    let text: String
    /// Code attached as context from a file (ADR 0117): `/abs/path:L17`.
    var source: String? = nil
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model: AppModel?

    private var location: PromptQuotes.Location? { source.flatMap(PromptQuotes.Location.init) }

    /// The file relative to the Session's folder, when it's inside it (the Files panel can show it).
    private var relativePath: String? {
        guard let location, let folder = model?.selectedSessionFolder else { return nil }
        return RelativePath.of(location.path, in: folder.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            QuoteBar(text: text, lineLimit: 6)
            HStack(spacing: theme.spacing.xs) {
                Text("Excerpt").font(.ui(.caption))
                if let location {
                    Text((location.path as NSString).lastPathComponent + ":" + CommentLines.short(location.line, location.lastLine))
                        .font(.uiMono(size: theme.type.uiCaption)).lineLimit(1).truncationMode(.middle)
                }
            }
            .foregroundStyle(.textSecondary)
        }
        .padding(theme.spacing.m)
        .frame(maxWidth: 260, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.15)))
        .contentShape(Rectangle())
        .onTapGesture {
            if let relativePath, let location { model?.showCode(relativePath, line: location.line) }
        }
        .help(location.map { $0.path + ", " + CommentLines.label($0.line, $0.lastLine).lowercased() } ?? "")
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
    /// When it was written. Read from its line, so only once the bar is built.
    var timestamp: () -> Date?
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

/// Which groups of rows show their action bar (`TranscriptRowView.barGroup`): the one the pointer is over, once the scroll
/// rests. Rows slide by under a still pointer while it goes on, and a bar for each took a frame or two.
@MainActor @Observable
final class HoverState {
    /// A count per group, so moving between two rows of one group never flickers whichever of exit and enter comes first.
    @ObservationIgnored private var counts: [ByteOffset: Int] = [:]
    private var shown: Set<ByteOffset> = []
    @ObservationIgnored var isScrolling = false { didSet { show() } }

    func set(_ group: ByteOffset, _ inside: Bool) {
        counts[group, default: 0] += inside ? 1 : -1
        if counts[group]! <= 0 { counts[group] = nil }
        show()
    }

    private func show() {
        let now = Set(counts.keys)
        if !isScrolling, now != shown { shown = now }
    }

    func contains(_ group: ByteOffset) -> Bool { shown.contains(group) }

    /// Another transcript: its groups can have the same offsets.
    func removeAll() {
        counts.removeAll()
        show()
    }
}

/// Every row of a group reports hover for the group, so the bar under a reply's last row shows wherever the pointer is in it.
private struct BarHover: ViewModifier {
    let group: ByteOffset?
    let hover: HoverState?
    @Environment(\.transcriptRow) private var row
    /// The group the pointer went into here: the one it leaves, whatever group the row (or the cell's next row) is in then.
    @State private var entered: ByteOffset?

    func body(content: Content) -> some View {
        if let hover, let group {
            content
                .contentShape(Rectangle())
                .onHover { enter($0 ? group : nil, hover) }
                // The reply got another last row: the pointer is over that group now. The cell shows another row: over none.
                .onChange(of: group) { if entered != nil { enter(group, hover) } }
                .onChange(of: row) { enter(nil, hover) }
                .onDisappear { enter(nil, hover) }  // its cell was swapped for another, the pointer still there
        } else {
            content
        }
    }

    private func enter(_ group: ByteOffset?, _ hover: HoverState) {
        guard group != entered else { return }
        if let entered { hover.set(entered, false) }
        if let group { hover.set(group, true) }
        entered = group
    }
}

// MARK: - Cells that show one row after another

extension EnvironmentValues {
    /// The row a transcript cell shows. Cells keep their views from one row to the next, so state
    /// that belongs to a row is tied to this (`RowHover`, `ownedByRow`). Nil outside the transcript, and for its tail.
    @Entry var transcriptRow: ShownRow? = nil
}

/// A row of one conversation (`TranscriptModel.contentID`): the table shows one Session after another in the same cells, and each
/// has a row at offset 0.
struct ShownRow: Hashable {
    var content: Int
    var row: ByteOffset
}

/// `@State var hovering = false` for a view inside a transcript row: false again once the cell shows another row.
@propertyWrapper
struct RowHover: DynamicProperty {
    @Environment(\.transcriptRow) private var row
    @State private var hovered: ShownRow??
    var wrappedValue: Bool {
        get { hovered == .some(row) }
        nonmutating set { hovered = newValue ? .some(row) : nil }
    }
}

/// Made again for each row, for views whose state can't be reset from outside: selectable `Text`, a text field's focus,
/// loaded images. The sizer keeps one: it has no state to leak, and a new one for every row it measures costs time.
/// (A view, not a modifier: a modifier's content keeps its state whatever ID it's given there.)
private struct OwnedByRow<Content: View>: View {
    let content: Content
    @Environment(\.transcriptRow) private var row
    @Environment(\.transcriptMeasuring) private var measuring
    var body: some View { content.id(measuring ? nil : row) }
}

extension View {
    func ownedByRow() -> some View { OwnedByRow(content: self) }
}

private struct ReplyAccessibilityActions: ViewModifier {
    let actions: RowActions?
    func body(content: Content) -> some View {
        if let actions, !actions.placeholder, case .reply = actions.kind {
            content
                .accessibilityAction(named: "Copy reply") { actions.copy() }
                .accessibilityAction(named: "Fork from here") { actions.fork() }
        } else {
            content
        }
    }
}

private struct PromptAccessibilityActions: ViewModifier {
    let actions: RowActions?
    func body(content: Content) -> some View {
        if let actions {
            content
                .accessibilityAction(named: "Copy message") { actions.copy() }
                .accessibilityAction(named: "Fork from before this message") { actions.fork() }
                // Only where they do something, like their buttons: not on the first message.
                .accessibilityActions {
                    if let rewind = actions.rewind { Button("Rewind to before this message", action: rewind) }
                    if let edit = actions.edit { Button("Edit message", action: edit) }
                }
        } else {
            content
        }
    }
}

/// An action bar, and its room, which is there whether the bar shows or not, so hovering never moves the transcript. It's only
/// the room until the bar first shows (`HoverState`): most rows are just scrolled by, and hidden buttons and a date for each
/// made the frame that brought it on screen late. From then on the bar stays while the cell shows the row, invisible, so a click
/// whose mouse-down briefly ends the hover isn't lost.
struct HoverBar<Bar: View>: View {
    let bar: Bar
    let visible: Bool
    @RowHover private var built  // false again for the cell's next row, like a hover
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            if visible || built {
                bar
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    .onAppear { built = true }
                    .ownedByRow()  // appears again when the cell shows another row
            }
        }
        .frame(height: theme.controls.icon)
    }
}

private struct BarTime: View {
    let date: Date?
    var body: some View {
        if let date {
            Text(date, format: .relative(presentation: .named))
                .font(.ui(.caption)).foregroundStyle(.textTertiary)
                .help(date.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

/// Under a reply: Copy, Fork from here, and when it was written.
private struct ReplyActionBar: View {
    @Environment(\.theme) private var theme
    let actions: RowActions

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            IconButton(systemImage: "doc.on.doc", help: "Copy reply", action: actions.copy)
            IconButton(systemImage: "arrow.triangle.branch", help: "Fork from here: a new Session that keeps the conversation up to this reply", action: actions.fork)
            BarTime(date: actions.timestamp()).padding(.leading, theme.spacing.s)
        }
        .padding(.leading, -theme.spacing.xs)
    }
}

/// Under your message, trailing: when you sent it, Fork, Rewind, Edit, Copy (the desktop app's order).
private struct PromptActionBar: View {
    @Environment(\.theme) private var theme
    let actions: RowActions

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            BarTime(date: actions.timestamp()).padding(.trailing, theme.spacing.s)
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
    }
}

/// Editing a sent message in place: the bubble becomes a text field. Send rewinds the conversation to before
/// the message and sends the new text (ADR 0059). Esc cancels.
private struct PromptEditor: View {
    @Binding var text: String
    /// The message's images are sent again with it (ADR 0170), so its text may be empty.
    var hasImages = false
    /// What the agent left running: it ends with the process (ADR 0225).
    var commands: [RunningCommand] = []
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
                Text(Self.note(commands: commands.count))
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    .lineLimit(1)  // the row keeps its height when a command ends meanwhile
                    .help(commands.map(\.command).joined(separator: "\n"))
                Spacer(minLength: 0)
                Button("Cancel", action: cancel).controlSize(.small)
                Button("Send", action: send)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasImages && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .wash(radius: theme.radius.bubble, opacity: 0.08)
        .padding(.leading, 72)  // raw: the editor starts where a long prompt bubble does
        .onAppear { focused = true }
    }

    static func note(commands: Int) -> String {
        switch commands {
        case 0: "The conversation after this message is set aside."
        case 1: "What comes after this message is set aside, and 1 running command is stopped."
        default: "What comes after this message is set aside, and \(commands) running commands are stopped."
        }
    }
}

/// The files a reply changed, at its end (ADR 0150), like the desktop app: one line per file, its name and the
/// lines added and removed; a click opens the file's changes in the Files panel.
struct TurnChangesCard: View {
    let changes: [ReplyFileChange]
    let open: (String) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(changes.indices, id: \.self) { i in
                TurnChangeLine(change: changes[i]) { open(changes[i].path) }
                if i < changes.count - 1 { Hairline() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files changed")
    }
}

private struct TurnChangeLine: View {
    let change: ReplyFileChange
    let action: () -> Void
    @RowHover private var hovering
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacing.s) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(.textSecondary)
                Text((change.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                DiffCounts(added: change.added, removed: change.removed, hidesZero: true)
                Spacer(minLength: 0)
            }
            .font(.reply(size: theme.type.secondary))
            .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(hovering ? Wash.hover : 0))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
        .help(change.path)
        .accessibilityLabel("\((change.path as NSString).lastPathComponent), \(change.added) lines added, \(change.removed) removed")
        .accessibilityHint("Opens its changes")
    }
}

/// "Forked from <parent>" under the last row a fork copied, like the desktop app (ADR 0176). The name opens the parent.
struct ForkMarkerView: View {
    let marker: ForkMarker
    let open: (SessionID) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Text("Forked from")
            Button { open(marker.parent) } label: {
                Text(marker.title).underline().lineLimit(1).truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .help("Open “\(marker.title)”")
        }
        .font(.reply(size: theme.type.secondary))
        .foregroundStyle(.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, theme.spacing.xl)
        .padding(.bottom, theme.spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Forked from \(marker.title)")
        .accessibilityHint("Opens it")
        .accessibilityAddTraits(.isLink)
        .accessibilityAction { open(marker.parent) }
    }
}
