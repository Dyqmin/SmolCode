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
        let last = message.shown.last { $0.block.kind != "text" || !$0.block.text.isEmpty }?.index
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
                case "tool_use":
                    // As the tool run its line starts (collapsed, "…" while it runs).
                    let name = block.tool ?? "tool"
                    row(.assistantMessage(messageID: message.id, offsets: [0]), last: index == last,
                        .toolRun(summary: ToolRunSummary.text(for: [ToolStep(name: name, callOffset: 0)]),
                                 steps: [RowContent.StepContent(name: name, detail: "", result: nil, isError: false)],
                                 hasError: false))
                default:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reply in progress")
    }

    /// The last block keeps the room of the reply's action bar (hidden, as when not hovered): the reply row
    /// that replaces it has the bar, so the swap doesn't change the height.
    private func row(_ row: TranscriptRow, last: Bool, _ content: RowContent) -> some View {
        TranscriptRowView(row: row, content: content, expanded: false, openSteps: [], toggle: {}, toggleStep: { _ in },
                          actions: last ? RowActions(kind: .reply(group: row.id, showsBar: true), timestamp: nil,
                                                     copy: {}, fork: {}, placeholder: true) : nil)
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
    @State private var answers: [String: String] = [:]
    @State private var other: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Label(title, systemImage: request.isQuestion ? "questionmark.bubble" : request.isPlanApproval ? "list.bullet.clipboard" : "hand.raised")
                .font(.ui(.headline))
                .labelStyle(TintedIconLabelStyle(tint: ThemeColor.needsYou.color))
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
        } else {
            code(compactJSON(input))
        }
    }

    // MARK: AskUserQuestion

    @ViewBuilder private var questions: some View {
        let qs = request.input["questions"]?.arrayValue ?? []
        ForEach(qs.indices, id: \.self) { i in
            let q = qs[i]
            let question = q["question"]?.stringValue ?? ""
            let multi = q["multiSelect"]?.boolValue ?? false
            VStack(alignment: .leading, spacing: theme.spacing.xs) {
                Text(question).font(.ui(.callout).weight(.medium)).fixedSize(horizontal: false, vertical: true)
                ForEach((q["options"]?.arrayValue ?? []).indices, id: \.self) { j in
                    let option = (q["options"]?.arrayValue ?? [])[j]
                    let label = option["label"]?.stringValue ?? ""
                    Toggle(isOn: Binding(get: { selected(question).contains(label) },
                                         set: { toggle(question, label, on: $0, multi: multi) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(label)
                            if let d = option["description"]?.stringValue { Text(d).font(.ui(.caption)).foregroundStyle(.secondary) }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                TextField("Other answer", text: Binding(get: { other[question] ?? "" }, set: { other[question] = $0 }))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func selected(_ q: String) -> [String] {
        (answers[q] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func toggle(_ q: String, _ label: String, on: Bool, multi: Bool) {
        var current = multi ? selected(q) : []
        if on { current.append(label) } else { current.removeAll { $0 == label } }
        answers[q] = current.joined(separator: ", ")
    }

    private var collectedAnswers: [String: String] {
        var result = answers.filter { !$0.value.isEmpty }
        for (q, text) in other where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            result[q] = [result[q], text].compactMap { $0 }.joined(separator: ", ")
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
                Button("Answer") { respond(.answer(request, answers: collectedAnswers)) }
                    .buttonStyle(.washProminent).keyboardShortcut(.defaultAction).disabled(collectedAnswers.isEmpty)
                Button("Skip") { respond(.allow(request)) }.buttonStyle(.wash)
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
