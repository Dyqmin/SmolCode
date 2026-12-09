import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// Rows after the persisted transcript while a headless turn runs: the prompt just sent, replies still
/// streaming, and requests that need the user. All are ephemeral (read-model.md, ADR 0005).
enum TailRow: Equatable, Identifiable {
    case prompt(String)
    case message(InFlightMessage)
    case request(ToolPermissionRequest)
    /// A `!` command not yet sent with a prompt (ADR 0068).
    case shell(ShellSnapshot)

    var id: String {
        switch self {
        case .prompt: "tail-prompt"
        case .shell(let s): "tail-shell-\(s.id)"
        case .message(let m): "tail-msg-\(m.id)"
        case .request(let r): "tail-req-\(r.requestID)"
        }
    }
}

/// A reply streaming in: its blocks not yet in the JSONL, drawn with the same views as the rows that replace
/// them (thinking as a collapsed "Thinking" run, text as Markdown), so the swap changes nothing on screen.
struct InFlightRowView: View {
    let message: InFlightMessage
    @Environment(\.theme) private var theme

    var body: some View {
        // The bar room goes to the last block that draws something: a text block that has started but has no
        // text yet draws nothing, and taking the room from the thinking row before it shrank the reply.
        let last = message.shown.last { b in
            b.block.kind == "text" ? !b.block.text.isEmpty : !(b.block.kind == "tool_use" && (TaskLists.isTaskListTool(b.block.tool) || b.block.tool == Questions.toolName))
        }?.index
        VStack(alignment: .leading, spacing: 0) {
            ForEach(message.shown, id: \.index) { index, block in
                switch block.kind {
                case "thinking":
                    row(.assistantMessage(messageID: message.id, offsets: [0]), last: index == last,
                        .toolRun(summary: "Thinking", steps: [RowContent.StepContent(isToolCall: false, name: "Thinking", detail: "",
                                                                    result: block.text.isEmpty ? nil : block.text, isError: false)],
                                 hasError: false))
                case "text" where !block.text.isEmpty:
                    row(.assistantMessage(messageID: message.id, offsets: [0]), last: index == last,
                        .assistant(blocks: StreamingMarkdown.blocks(block.text), thinking: nil, unsupportedBlocks: []))
                case "tool_use" where TaskLists.isTaskListTool(block.tool) || block.tool == Questions.toolName:
                    EmptyView()  // shown as the Task list (ADR 0104) or the question card (ADR 0107) instead
                case "tool_use":
                    // As the tool run its line starts (collapsed, "…" while it runs).
                    // The name arrives with the block's start; until then it reads "Working" (ADR 0105).
                    let name = block.tool ?? "tool"
                    row(.assistantMessage(messageID: message.id, offsets: [0]), last: index == last,
                        .toolRun(summary: block.tool == nil ? "Working" : ToolRunSummary.text(for: [ToolStep(name: name, callOffset: 0)]),
                                 steps: [RowContent.StepContent(name: name, detail: "", result: nil, isError: false)],
                                 hasError: false), running: true)
                default:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.replyStreams, true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reply in progress")
    }

    /// The last block keeps the room of the reply's action bar (hidden, as when not hovered): the reply row
    /// that replaces it has the bar, so the swap doesn't change the height.
    private func row(_ row: TranscriptRow, last: Bool, _ content: RowContent, running: Bool = false) -> some View {
        TranscriptRowView(row: row, content: content, expanded: false, openSteps: [], toggle: {}, toggleStep: { _ in },
                          actions: last ? RowActions(kind: .reply(group: row.id, showsBar: true), timestamp: nil,
                                                     copy: {}, fork: {}, placeholder: true) : nil,
                          runningStep: running ? 0 : nil)
    }
}

/// A streaming reply's parsed blocks, by text. Each update is shown twice (measured for the row height, then
/// drawn) and SwiftUI compares it with the previous update's: parsing once, and reusing the previous update's
/// blocks where they're unchanged, makes those comparisons pointer checks (`AttributedString` compares equal
/// storage at once) instead of walks over every paragraph of a growing reply.
@MainActor
enum StreamingMarkdown {
    private static var recent: [(text: String, blocks: [MarkdownBlock])] = []

    static func blocks(_ text: String) -> [MarkdownBlock] {
        if let hit = recent.first(where: { $0.text == text }) { return hit.blocks }
        var blocks = MarkdownBlocks.parse(text)
        // The text a reply had a moment ago: its blocks before the last one are done (only the last one grows).
        if let previous = recent.first(where: { text.hasPrefix($0.text) })?.blocks {
            for i in 0..<min(previous.count - 1, blocks.count) {
                guard blocks[i] == previous[i] else { break }
                blocks[i] = previous[i]
            }
        }
        recent.insert((text, blocks), at: 0)
        if recent.count > 4 { recent.removeLast() }
        return blocks
    }
}

/// An inline card for a request that needs the user: a tool approval, a question, or a plan. Never a modal
/// (principles.md, "Reading and resuming"). Shows what will run, which files it touches, and the reason.
struct ApprovalCardView: View {
    @Environment(\.theme) private var theme
    let request: ToolPermissionRequest
    /// The agent's stated reason: the assistant text just before the request.
    let reason: String?
    let respond: (PermissionDecision) -> Void
    /// For a proposed plan: open it in the Plan view, its comment count, and the plan decisions (ADR 0072).
    var plan: PlanCardActions? = nil
    /// AskUserQuestion: the question shown, chosen option labels, "Other" chosen, and its text, by question.
    @State private var page = 0
    @State private var selected: [String: [String]] = [:]
    @State private var otherOn: [String: Bool] = [:]
    @State private var other: [String: String] = [:]
    @FocusState private var otherFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Label(title, systemImage: request.isQuestion ? "questionmark.bubble" : request.isPlanApproval ? "list.bullet.clipboard" : "hand.raised")
                .font(.ui(.headline))
                .labelStyle(TintedIconLabelStyle(tint: ThemeColor.needsYou.color))
            if let mcp = MCPToolName(request.toolName) {
                // The CLI's display name drops the server (`GetAccessibleAtlassianResources`); say where it runs.
                Text("A tool of the MCP server \(mcp.serverLabel)").font(.ui(.callout)).foregroundStyle(.secondary)
            }
            if request.isQuestion { questions } else if request.isPlanApproval { planSummary } else { toolDetails }
            if let reason, !reason.isEmpty, !request.isQuestion, !request.isPlanApproval {
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text("Reason").font(.ui(.caption)).foregroundStyle(.secondary)
                    Text(reason).lineLimit(4).font(.ui(.callout)).fixedSize(horizontal: false, vertical: true)
                }
            }
            buttons
        }
        .padding(theme.spacing.ml)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.bubble, tint: ThemeColor.needsYou.color)
        .padding(.vertical, theme.spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs you: \(title)")
    }

    private var title: String {
        if request.isQuestion { return "Claude has a question" }
        if request.isPlanApproval { return "Claude proposed a plan" }
        return "Allow \(request.displayName ?? request.toolName)?"
    }

    // MARK: Tool approval

    @ViewBuilder private var toolDetails: some View {
        let input = request.input
        if let command = input["command"]?.stringValue {
            code(command)
            if let d = request.description ?? input["description"]?.stringValue { Text(d).font(.ui(.callout)).foregroundStyle(.secondary) }
        } else if let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue {
            Label(path, systemImage: "doc").font(.uiMono(.callout)).lineLimit(2).truncationMode(.middle)
            if let old = input["old_string"]?.stringValue, let new = input["new_string"]?.stringValue {
                code("− " + old.prefix(400).replacingOccurrences(of: "\n", with: "\n− ")
                     + "\n+ " + new.prefix(400).replacingOccurrences(of: "\n", with: "\n+ "))
            } else if let content = input["content"]?.stringValue {
                code(String(content.prefix(600)))
            }
        } else if input.objectValue?.isEmpty != true, input != .null {
            code(compactJSON(input))
        }
    }

    // MARK: AskUserQuestion

    /// One question at a time, like the desktop app: "1 of 2" with arrows, Skip and Next (Answer on the last).
    private var questionList: [JSONValue] { request.input["questions"]?.arrayValue ?? [] }

    @ViewBuilder private var questions: some View {
        let qs = questionList
        if qs.indices.contains(page) {
            let q = qs[page]
            let question = q["question"]?.stringValue ?? ""
            let multi = q["multiSelect"]?.boolValue ?? false
            let options = q["options"]?.arrayValue ?? []
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                    if let header = q["header"]?.stringValue, !header.isEmpty {
                        Text(header).font(.ui(.caption).weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xxs)
                            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
                    }
                    Text(question).font(.ui(.callout).weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: theme.spacing.s)
                    if qs.count > 1 { pager(qs.count) }
                }
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    ForEach(options.indices, id: \.self) { j in
                        let label = options[j]["label"]?.stringValue ?? ""
                        QuestionOptionRow(label: label, detail: options[j]["description"]?.stringValue, multi: multi,
                                          on: selected[question, default: []].contains(label)) {
                            choose(question, label, multi: multi)
                        }
                    }
                    QuestionOptionRow(label: "Other", detail: nil, multi: multi, on: otherOn[question] == true) {
                        chooseOther(question, multi: multi)
                    }
                    if otherOn[question] == true {
                        TextField("Your answer", text: Binding(get: { other[question] ?? "" }, set: { other[question] = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .focused($otherFocused)
                            .onSubmit(next)
                            .padding(.leading, theme.controls.icon + theme.spacing.s)
                    }
                }
                if let preview = preview(q, options: options, question: question) { code(preview) }
            }
        }
    }

    /// "1 of 2" between back and forward arrows.
    private func pager(_ count: Int) -> some View {
        HStack(spacing: theme.spacing.xxs) {
            IconButton(systemImage: "chevron.left", help: "Previous question") { page = max(page - 1, 0) }
                .disabled(page == 0)
            Text("\(page + 1) of \(count)").font(.ui(.caption)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            IconButton(systemImage: "chevron.right", help: "Next question") { page = min(page + 1, count - 1) }
                .disabled(page == count - 1)
        }
    }

    /// The chosen option's `preview` (a mockup or code to compare options by), if it has one.
    private func preview(_ q: JSONValue, options: [JSONValue], question: String) -> String? {
        options.last { selected[question, default: []].contains($0["label"]?.stringValue ?? "") }?["preview"]?.stringValue
    }

    private func choose(_ q: String, _ label: String, multi: Bool) {
        var current = multi ? selected[q, default: []] : []
        if selected[q, default: []].contains(label) { current.removeAll { $0 == label } } else { current.append(label) }
        selected[q] = current
        if !multi { otherOn[q] = false }
    }

    private func chooseOther(_ q: String, multi: Bool) {
        let on = !(otherOn[q] ?? false)
        otherOn[q] = on
        if on, !multi { selected[q] = [] }
        otherFocused = on
    }

    /// Next question, or the answers on the last one. Answering nothing at all is the same as skipping.
    private func next() {
        if page < questionList.count - 1 {
            page += 1
        } else if collectedAnswers.isEmpty {
            respond(.allow(request))
        } else {
            respond(.answer(request, answers: collectedAnswers))
        }
    }

    /// Skips the shown question: its answer is dropped.
    private func skip() {
        guard questionList.indices.contains(page), let q = questionList[page]["question"]?.stringValue else { return next() }
        selected[q] = nil
        otherOn[q] = nil
        other[q] = nil
        next()
    }

    private var collectedAnswers: [String: String] {
        var result: [String: String] = [:]
        for q in questionList.compactMap({ $0["question"]?.stringValue }) {
            var parts = selected[q, default: []]
            if otherOn[q] == true, let text = other[q]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                parts.append(text)
            }
            if !parts.isEmpty { result[q] = parts.joined(separator: ", ") }
        }
        return result
    }

    // MARK: ExitPlanMode

    @ViewBuilder private var planSummary: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(request.planTitle).font(.ui(.callout)).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if let plan {
                Button(action: plan.open) { Text("Open plan").foregroundStyle(Color(nsColor: .linkColor)) }
                    .buttonStyle(.plain).accessibilityAddTraits(.isLink)
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        HStack(spacing: theme.spacing.s) {
            if request.isQuestion {
                let last = page >= questionList.count - 1
                Spacer()
                Button("Skip", action: skip).buttonStyle(.wash)
                    .help(questionList.count > 1 ? "Skip this question" : "Don't answer")
                Button(last ? "Answer" : "Next", action: next)
                    .buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
                    .disabled(last && collectedAnswers.isEmpty)
            } else if request.isPlanApproval, let plan {
                PlanDecisionBar(commentCount: plan.commentCount(), decide: plan.decide)
            } else if request.isPlanApproval {
                Button("Accept") { respond(.allow(request)) }.buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
                Button("Revise…") { respond(.deny(message: "The user wants to keep planning.")) }.buttonStyle(.wash)
            } else {
                Button("Allow Once") { respond(.allow(request)) }.buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
                if request.permissionSuggestions.contains(where: { $0["destination"]?.stringValue == "session" }) {
                    Button("Allow for This Session") { respond(.allow(request, rememberingFor: "session")) }
                        .buttonStyle(.wash).help(suggestionHelp("session"))
                }
                if let always = ["localSettings", "projectSettings", "userSettings"].first(where: { d in
                    request.permissionSuggestions.contains { $0["destination"]?.stringValue == d } }) {
                    Button("Always Allow") { respond(.allow(request, rememberingFor: always)) }
                        .buttonStyle(.wash).help(suggestionHelp(always) + " Claude Code saves this rule in its settings.")
                }
                Spacer()
                Button("Deny", role: .destructive) { respond(.deny(message: "The user denied this.")) }.buttonStyle(.wash)
            }
        }
    }

    private func suggestionHelp(_ destination: String) -> String {
        request.permissionSuggestions.filter { $0["destination"]?.stringValue == destination }
            .map { s in [s["type"]?.stringValue, s["mode"]?.stringValue].compactMap { $0 }.joined(separator: " ") }
            .joined(separator: "; ")
    }

    private func code(_ s: String) -> some View {
        Text(s)
            .font(.uiMono(size: theme.type.uiSmall))
            .lineLimit(12)
            .textSelection(.enabled)
            .padding(theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: theme.radius.control, opacity: 0.06)
    }

    private func compactJSON(_ v: JSONValue) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return (try? String(decoding: enc.encode(v), as: UTF8.self)).map { String($0.prefix(800)) } ?? ""
    }
}

/// One choice of a question: a radio button (one answer) or a checkbox (several), its label and description.
private struct QuestionOptionRow: View {
    let label: String
    let detail: String?
    let multi: Bool
    let on: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: theme.controls.icon)
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text(label).font(.ui(.callout))
                    if let detail { Text(detail).font(.ui(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, theme.spacing.xs).padding(.horizontal, theme.spacing.xs)
            .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(multi ? "One of several answers" : "The answer")
    }
}

/// A label whose icon carries a color (the Attention color on approval cards); the title stays primary.
struct TintedIconLabelStyle: LabelStyle {
    @Environment(\.theme) private var theme
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: theme.spacing.s) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

/// What the approval card needs for a proposed plan (ADR 0072).
struct PlanCardActions {
    var open: () -> Void
    var commentCount: () -> Int
    var decide: (PlanDecision) -> Void
}
