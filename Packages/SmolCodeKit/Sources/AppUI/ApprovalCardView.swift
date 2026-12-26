import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// Rows after the persisted transcript while a headless turn runs: the prompt just sent, replies still
/// streaming, and requests that need the user. All are ephemeral (read-model.md, ADR 0005).
enum TailRow: Equatable, Identifiable {
    /// `waiting`: which of the messages waiting for Claude it is.
    case prompt(String, images: [ShownImage] = [], waiting: Int = 0)
    case message(InFlightMessage)
    case request(ToolPermissionRequest)
    /// A `!` command not yet sent with a prompt (ADR 0068).
    case shell(ShellSnapshot)
    /// "Start this in its own Session?", while its call has no line in the file (Codex, ADR 0216).
    case offer(NestedCard)

    var id: String {
        switch self {
        case .prompt(_, _, let waiting): "tail-prompt" + (waiting == 0 ? "" : "-\(waiting)")
        case .shell(let s): "tail-shell-\(s.id)"
        case .message(let m): "tail-msg-\(m.id)"
        case .request(let r): "tail-req-\(r.requestID)"
        case .offer(let card): "tail-offer-\(card.record.id)"
        }
    }
}

/// A reply streaming in: its blocks not yet in the JSONL, drawn with the same views as the rows that replace
/// them (thinking as a collapsed "Thinking" run, text as Markdown), so the swap changes nothing on screen.
struct InFlightRowView: View {
    let message: InFlightMessage
    @Environment(\.theme) private var theme

    var body: some View {
        let parts = Self.parts(message.shown)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(parts.indices, id: \.self) { i in
                // The bar room goes to the last part: a text block with no text yet is left out of `parts`.
                let row = TranscriptRow.assistantMessage(messageID: message.id, offsets: [0])
                switch parts[i] {
                case .text(let text):
                    self.row(row, last: i == parts.count - 1,
                             .assistant(blocks: StreamingMarkdown.blocks(text), thinking: nil, unsupportedBlocks: []))
                case .run(let blocks):
                    self.row(row, last: i == parts.count - 1, Self.run(blocks), running: Self.runningStep(blocks))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.replyStreams, true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reply in progress")
    }

    /// A streaming reply in the rows its JSONL lines will make: text, and runs of thinking and tool calls between
    /// texts, each run one step group as the read model groups it, so a step's line landing doesn't merge two rows
    /// into one. Task list and question calls are left out (the Task list, ADR 0104, and question card, ADR 0107,
    /// show them), the next step (its card comes with its line), and so is a text block with no text yet, and thinking with no text: its JSONL line gets no step
    /// (`BlockHead.isEmptyThinking`), so a "Thinking" run here vanished at the swap and the transcript shrank.
    enum Part { case text(String), run([InFlightMessage.Block]) }

    static func parts(_ shown: [(index: Int, block: InFlightMessage.Block)]) -> [Part] {
        var parts: [Part] = []
        for (_, block) in shown {
            switch block.kind {
            case "text" where !block.text.isEmpty:
                parts.append(.text(block.text))
            case "thinking" where block.text.isEmpty:
                continue
            case "thinking", "tool_use":
                if block.kind == "tool_use", TaskLists.isTaskListTool(block.tool) || block.tool == Questions.toolName || NextSteps.isNextStepTool(block.tool) { continue }
                // A nested Session's row comes with the call's line: "Working" stays until then, so nothing goes in between.
                var block = block
                if NestedSessions.isStartTool(block.tool) { block.tool = nil }
                if case .run(let run) = parts.last { parts[parts.count - 1] = .run(run + [block]) } else { parts.append(.run([block])) }
            default:
                continue
            }
        }
        return parts
    }

    /// A run's step group: "Thinking" while it holds only thinking, else its tool calls' summary; a call's name
    /// arrives with its block's start, and until then it reads "Working" (ADR 0105).
    static func run(_ blocks: [InFlightMessage.Block]) -> RowContent {
        let steps = blocks.map { b in
            b.kind == "thinking"
                ? RowContent.StepContent(isToolCall: false, name: "Thinking", detail: "", result: b.text.isEmpty ? nil : b.text, isError: false)
                : RowContent.StepContent(name: b.tool ?? "tool", detail: "", result: nil, isError: false)
        }
        let tools = blocks.filter { $0.kind == "tool_use" }
        let summary = tools.isEmpty ? "Thinking"
            : tools.last?.tool == nil ? "Working"
            : ToolRunSummary.text(for: tools.enumerated().map { ToolStep(name: $1.tool ?? "tool", toolKind: $1.toolKind, callOffset: ByteOffset($0)) })
        return .toolRun(summary: summary, steps: steps, hasError: false)
    }

    /// The run's last tool call, still streaming in, is its running step.
    static func runningStep(_ blocks: [InFlightMessage.Block]) -> Int? {
        blocks.lastIndex { $0.kind == "tool_use" }
    }

    /// The last block keeps the room of the reply's action bar (hidden, as when not hovered): the reply row
    /// that replaces it has the bar, so the swap doesn't change the height.
    private func row(_ row: TranscriptRow, last: Bool, _ content: RowContent, running: Int? = nil) -> some View {
        TranscriptRowView(row: row, content: content, expanded: false, openSteps: [], toggle: {}, toggleStep: { _ in },
                          actions: last ? RowActions(kind: .reply(group: row.id, showsBar: true), timestamp: nil,
                                                     copy: {}, fork: {}, placeholder: true) : nil,
                          runningStep: running)
    }
}

/// A streaming reply's parsed blocks, by text. Each update is shown twice (measured for the row height, then
/// drawn) and SwiftUI compares it with the previous update's: parsing once, and reusing the previous update's
/// blocks where they're unchanged, makes those comparisons pointer checks (`AttributedString` compares equal
/// storage at once) instead of walks over every paragraph of a growing reply. A text that continues an earlier one is
/// parsed again only from where the added text can change it (`restart`): parsing all of it on every update made a
/// long reply's updates cost more and more.
@MainActor
enum StreamingMarkdown {
    private struct Parse {
        let text: String
        let blocks: [MarkdownBlock]
        /// Where a text continuing this one is parsed from: a line's UTF-8 offset in `text`, and the index of the first
        /// block from there. Nil: parsed whole (this one may hold a link reference definition, which reaches back).
        let tail: (offset: Int, block: Int)?
    }

    private static var recent: [Parse] = []

    static func blocks(_ text: String) -> [MarkdownBlock] {
        if let hit = recent.first(where: { $0.text == text }) { return hit.blocks }
        // The text a reply had a moment ago: its blocks before the last one are done (only the last one grows).
        let previous = recent.first { text.utf8.starts(with: $0.text.utf8) }
        let parse = previous.flatMap { continued(text, from: $0) } ?? whole(text, previous: previous)
        recent.insert(parse, at: 0)
        if recent.count > 4 { recent.removeLast() }
        return parse.blocks
    }

    private static func whole(_ text: String, previous: Parse?) -> Parse {
        let parsed = MarkdownBlocks.parseTracked(text)
        let blocks = reusing(parsed.blocks, from: previous?.blocks ?? [], at: 0)
        let tail = mayDefineLinks(text.utf8[...]) ? nil : restart(parsed.starts, in: text.utf8[...])
        return Parse(text: text, blocks: blocks, tail: tail)
    }

    /// `text` parsed from where `previous` said, the blocks before that kept.
    private static func continued(_ text: String, from previous: Parse) -> Parse? {
        guard let tail = previous.tail else { return nil }
        let utf8 = text.utf8
        // From the last byte it had: a `]` there and a `:` now.
        let added = utf8[utf8.index(utf8.startIndex, offsetBy: max(0, previous.text.utf8.count - 1))...]
        guard !mayDefineLinks(added) else { return nil }
        let suffix = String(text[utf8.index(utf8.startIndex, offsetBy: tail.offset)...])
        let parsed = MarkdownBlocks.parseTracked(suffix)
        let blocks = Array(previous.blocks[..<tail.block]) + reusing(parsed.blocks, from: previous.blocks, at: tail.block)
        let next = restart(parsed.starts, in: suffix.utf8[...]).map { (offset: tail.offset + $0.offset, block: tail.block + $0.block) }
        return Parse(text: text, blocks: blocks, tail: next)
    }

    /// Where to parse a text that continues `text` from: its last top-level block that starts before its last line.
    /// That line isn't finished, and what it turns into can change the block before it (a table's next row, a
    /// paragraph's next line, an underline that makes a paragraph a heading). Every line before it is final, and so is
    /// every block that ended before the last one starting before it. (Nil `starts`: not known, so parsed whole.)
    private static func restart(_ starts: [(line: Int, block: Int)]?, in text: Substring.UTF8View) -> (offset: Int, block: Int)? {
        guard let starts else { return nil }
        let lines = lineStarts(text)
        guard let start = starts.last(where: { $0.line < lines.count }), start.line >= 1 else { return (0, 0) }
        return (lines[start.line - 1], start.block)
    }

    /// `blocks` (parsed from `at` on), with `previous`'s blocks from `at` where they're equal, up to its last one (that
    /// one grows): equal blocks then share storage, so later comparisons are pointer checks.
    private static func reusing(_ blocks: [MarkdownBlock], from previous: [MarkdownBlock], at: Int) -> [MarkdownBlock] {
        var blocks = blocks
        for i in blocks.indices {
            guard at + i < previous.count - 1, blocks[i] == previous[at + i] else { break }
            blocks[i] = previous[at + i]
        }
        return blocks
    }

    /// A link reference definition (`[label]: url`) applies to the whole text, before it too: such a text is parsed whole.
    private static func mayDefineLinks(_ text: Substring.UTF8View) -> Bool {
        var bracket = false
        for byte in text {
            if bracket, byte == UInt8(ascii: ":") { return true }
            bracket = byte == UInt8(ascii: "]")
        }
        return false
    }

    /// Where each line starts, in UTF-8 bytes (the first at 0): after `\n`, `\r\n` or a lone `\r`, as CommonMark counts
    /// lines. A text ending in a line break ends with an empty line.
    private static func lineStarts(_ text: Substring.UTF8View) -> [Int] {
        var starts = [0], i = 0, afterCR = false
        for byte in text {
            i += 1
            if byte == UInt8(ascii: "\n") {
                if afterCR { starts[starts.count - 1] = i } else { starts.append(i) }
                afterCR = false
            } else if byte == UInt8(ascii: "\r") {
                starts.append(i)
                afterCR = true
            } else {
                afterCR = false
            }
        }
        return starts
    }
}

/// An inline card for a request that needs the user: a tool approval, a question, or a plan. Never a modal
/// (principles.md, "Reading and resuming"). Shows what will run, which files it touches, and the reason.
struct ApprovalCardView: View {
    @Environment(\.theme) private var theme
    let request: ToolPermissionRequest
    let agent: String
    /// The agent's stated reason: the assistant text just before the request.
    let reason: String?
    let respond: (PermissionDecision) -> Void
    /// For a proposed plan: open it in the Plan view, its comment count, and the plan decisions (ADR 0072).
    var plan: PlanCardActions? = nil
    /// The nested Session that asks, when this isn't its own transcript (ADR 0206). Return then doesn't answer: the card
    /// can appear while the user is busy with this Session.
    var from: (title: String, open: () -> Void)? = nil
    /// AskUserQuestion: the question shown, chosen option labels, "Other" chosen, and its text, by question.
    @State private var page = 0
    @State private var selected: [String: [String]] = [:]
    @State private var otherOn: [String: Bool] = [:]
    @State private var other: [String: String] = [:]
    @FocusState private var otherFocused: Bool
    /// An MCP server's form: what's been filled in so far; nil until then, for the fields' own defaults.
    @State private var entered: [String: JSONValue]?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            if let from {
                HStack(spacing: theme.spacing.xs) {
                    Text("Request from").fixedSize()
                    Button(action: from.open) { Text(from.title).underline().lineLimit(1).truncationMode(.tail) }
                        .buttonStyle(.plain).help("Open “\(from.title)”")
                }
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
            Label(title, systemImage: request.form.map { $0.url == nil ? "square.and.pencil" : "link" } ?? (request.isQuestion ? "questionmark.bubble" : request.isPlanApproval ? "list.bullet.clipboard" : "hand.raised"))
                .font(.ui(.headline))
                .labelStyle(TintedIconLabelStyle(tint: ThemeColor.needsYou.color))
            if let mcp = MCPToolName(request.toolName) {
                // The CLI's display name drops the server (`GetAccessibleAtlassianResources`); say where it runs.
                Text("A tool of the MCP server \(mcp.serverLabel)").font(.ui(.callout)).foregroundStyle(.textSecondary)
            }
            if let form = request.form {
                MCPFormView(form: form, values: Binding(get: { formValues }, set: { entered = $0 }))
            } else if request.isQuestion { questions } else if request.isPlanApproval { planSummary } else { toolDetails }
            if let reason, !reason.isEmpty, reason != shownDescription, !request.isQuestion, !request.isPlanApproval, request.form == nil {
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text("Reason").font(.ui(.caption)).foregroundStyle(.textSecondary)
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
        if let form = request.form { return form.url == nil ? "\(form.server) asks for input" : "\(form.server) wants to open a page" }
        if request.isQuestion { return "\(agent) has a question" }
        if request.isPlanApproval { return "\(agent) proposed a plan" }
        return "Allow \(request.displayName ?? request.toolName)?"
    }

    // MARK: Tool approval

    /// Under a command: what it does, in the agent's words. As the reason too, it would say the same twice.
    private var shownDescription: String? {
        request.input["command"]?.stringValue == nil ? nil : request.description ?? request.input["description"]?.stringValue
    }

    @ViewBuilder private var toolDetails: some View {
        let input = request.input
        if !request.access.isEmpty {
            code(request.access.joined(separator: "\n"))
        } else if let command = input["command"]?.stringValue {
            code(command)
            if let d = shownDescription { Text(d).font(.ui(.callout)).foregroundStyle(.textSecondary) }
        } else if let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue {
            Label(path, systemImage: "doc").font(.uiMono(.callout)).lineLimit(2).truncationMode(.middle).help(path)
            if let old = input["old_string"]?.stringValue, let new = input["new_string"]?.stringValue {
                ApprovalCode(preview: .edit(old: old, new: new))
            } else if let content = input["content"]?.stringValue ?? input["new_source"]?.stringValue {
                code(content)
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
                        Text(header).font(.ui(.caption).weight(.medium)).foregroundStyle(.textSecondary)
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
                    if !options.isEmpty, q["isOther"]?.boolValue != false {
                        QuestionOptionRow(label: "Other", detail: nil, multi: multi, on: otherOn[question] == true) {
                            chooseOther(question, multi: multi)
                        }
                    }
                    if typesAnswer(q) {
                        let text = Binding(get: { other[question] ?? "" }, set: { other[question] = $0 })
                        Group {
                            if q["isSecret"]?.boolValue == true { SecureField("Your answer", text: text) } else { TextField("Your answer", text: text) }
                        }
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

    /// The answer is typed: "Other" is chosen, or there's nothing to choose from.
    private func typesAnswer(_ q: JSONValue) -> Bool {
        otherOn[q["question"]?.stringValue ?? ""] == true || q["options"]?.arrayValue?.isEmpty != false
    }

    private var formValues: [String: JSONValue] {
        entered ?? Dictionary((request.form?.fields ?? []).compactMap { f in f.initial.map { (f.id, $0) } }) { first, _ in first }
    }

    /// "1 of 2" between back and forward arrows.
    private func pager(_ count: Int) -> some View {
        HStack(spacing: theme.spacing.xxs) {
            IconButton(systemImage: "chevron.left", help: "Previous question") { page = max(page - 1, 0) }
                .disabled(page == 0)
            Text("\(page + 1) of \(count)").font(.ui(.caption)).foregroundStyle(.textSecondary).monospacedDigit().fixedSize()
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
        for item in questionList {
            guard let q = item["question"]?.stringValue else { continue }
            var parts = selected[q, default: []]
            if typesAnswer(item), let text = other[q]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                parts.append(text)
            }
            if !parts.isEmpty { result[q] = parts.joined(separator: ", ") }
        }
        return result
    }

    // MARK: ExitPlanMode

    @ViewBuilder private var planSummary: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(request.planTitle).font(.ui(.callout)).foregroundStyle(.textSecondary).lineLimit(2)
            Spacer()
            if let plan {
                Button(action: plan.open) { Text("Open plan").foregroundStyle(Color(nsColor: .linkColor)) }
                    .buttonStyle(.plain).accessibilityAddTraits(.isLink)
            }
        }
    }

    // MARK: Buttons

    private var returnKey: KeyboardShortcut? { from == nil ? .defaultAction : nil }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: theme.spacing.s) {
            if let form = request.form {
                Button("Decline", role: .destructive) { respond(.deny(message: "")) }.buttonStyle(.wash)
                Spacer()
                if let url = form.url {
                    Button("Open in Browser") {
                        NSWorkspace.shared.open(url)
                        respond(.allow(request))
                    }
                    .buttonStyle(.washProminent).keyboardShortcut(returnKey)
                } else {
                    Button("Accept") { respond(.allow(updatedInput: .object(formValues))) }
                        .buttonStyle(.washProminent).keyboardShortcut(returnKey)
                        .disabled(!form.fields.allSatisfy { $0.accepts(formValues[$0.id]) })
                }
            } else if request.isQuestion {
                let last = page >= questionList.count - 1
                Spacer()
                Button("Skip", action: skip).buttonStyle(.wash)
                    .help(questionList.count > 1 ? "Skip this question" : "Don't answer")
                Button(last ? "Answer" : "Next", action: next)
                    .buttonStyle(.washProminent).keyboardShortcut(returnKey)
                    .disabled(last && collectedAnswers.isEmpty)
            } else if request.isPlanApproval, let from {
                Spacer()  // a plan is read and decided where it was written
                Button("Open Session", action: from.open).buttonStyle(.washProminent)
            } else if request.isPlanApproval, let plan {
                PlanDecisionBar(commentCount: plan.commentCount(), decide: plan.decide)
            } else if request.isPlanApproval {
                Button("Revise…") { respond(.deny(message: "The user wants to keep planning.")) }.buttonStyle(.wash)
                Spacer()
                Button("Accept") { respond(.allow(request)) }.buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
            } else {
                // The primary button ends the row, as in every card and sheet (ADR 0188); the wider grants sit further from it.
                Button("Deny", role: .destructive) { respond(.deny(message: "The user denied this.")) }.buttonStyle(.wash)
                Spacer()
                if let always = ["localSettings", "projectSettings", "userSettings"].first(where: { d in
                    request.permissionSuggestions.contains { $0["destination"]?.stringValue == d } }) {
                    Button("Always Allow") { respond(.allow(request, rememberingFor: always)) }
                        .buttonStyle(.wash).help(suggestionHelp(always))
                }
                if request.permissionSuggestions.contains(where: { $0["destination"]?.stringValue == "session" }) {
                    Button("Allow for This Session") { respond(.allow(request, rememberingFor: "session")) }
                        .buttonStyle(.wash).help(suggestionHelp("session"))
                }
                Button("Allow Once") { respond(.allow(request)) }.buttonStyle(.washProminent).keyboardShortcut(returnKey)
            }
        }
    }

    private func suggestionHelp(_ destination: String) -> String {
        let suggestions = request.permissionSuggestions.filter { $0["destination"]?.stringValue == destination }
        // Another harness says it in its own words.
        if let help = suggestions.lazy.compactMap({ $0["help"]?.stringValue }).first { return help }
        let what = suggestions
            .map { s in [s["type"]?.stringValue, s["mode"]?.stringValue].compactMap { $0 }.joined(separator: " ") }
            .joined(separator: "; ")
        return destination == "session" ? what : what + " Claude Code saves this rule in its settings."
    }

    private func code(_ s: String) -> some View { ApprovalCode(preview: ApprovalPreview(s)) }

    private func compactJSON(_ v: JSONValue) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return (try? String(decoding: enc.encode(v), as: UTF8.self)) ?? ""
    }
}

/// The start of what a request will run or write, and whether that's all of it. The cut is made here, never by the
/// text's line limit, so the card always knows when it isn't showing everything and can say so.
struct ApprovalPreview: Equatable {
    static let maxLines = 12, maxCharacters = 800

    let full: String
    let shown: String
    var isCut: Bool { shown != full }
    /// "40 lines", or the characters when only a long line was cut.
    var sizeLabel: String {
        let lines = Self.lineCount(full)
        return lines > Self.lineCount(shown) ? "\(lines) lines" : "\(full.count.formatted()) characters"
    }
    var showAllTitle: String { "Show all \(sizeLabel)" }

    init(_ text: String) {
        full = text
        shown = Self.head(text, lines: Self.maxLines, characters: Self.maxCharacters)
    }

    private init(full: String, shown: String) { self.full = full; self.shown = shown }

    /// An edit as removed and added lines. Each side is cut on its own, so a long old text can't push the new one out.
    static func edit(old: String, new: String) -> ApprovalPreview {
        func marked(_ s: String, _ mark: String) -> String { mark + s.replacingOccurrences(of: "\n", with: "\n" + mark) }
        func short(_ s: String) -> String {
            let head = head(s, lines: maxLines / 2, characters: maxCharacters / 2)
            return head == s ? s : head + "…"
        }
        return ApprovalPreview(full: marked(old, "− ") + "\n" + marked(new, "+ "),
                               shown: marked(short(old), "− ") + "\n" + marked(short(new), "+ "))
    }

    private static func head(_ text: String, lines: Int, characters: Int) -> String {
        // A final newline isn't a line of its own.
        let body = text.last?.isNewline == true ? text.dropLast() : text[...]
        let parts = body.split(maxSplits: lines, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let end = parts.count > lines ? parts[lines - 1].endIndex : text.endIndex
        return String(text[..<end].prefix(characters))
    }

    private static func lineCount(_ s: String) -> Int {
        s.count(where: \.isNewline) + (s.last?.isNewline == true ? 0 : 1)
    }
}

/// What will run or be written, in code: its start, and all of it, scrolling, after "Show all".
private struct ApprovalCode: View {
    let preview: ApprovalPreview
    @State private var expanded = false
    @State private var fullHeight: CGFloat = .infinity
    @Environment(\.theme) private var theme
    /// The tallest the opened text gets, so the card's buttons stay in a small window.
    private static let maxHeight: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            if expanded {
                ScrollView {
                    text(preview.full)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .scrollIndicatorsFlash(onAppear: true)
                .frame(height: min(fullHeight, Self.maxHeight))
            } else {
                text(preview.shown)
            }
            if preview.isCut {
                HStack(spacing: theme.spacing.s) {
                    Button(expanded ? "Show less" : preview.showAllTitle) { expanded.toggle() }
                        .buttonStyle(.wash)
                    // The box can end between two lines, and the scroller hides: say that there's more.
                    if expanded, fullHeight > Self.maxHeight {
                        Text("\(preview.sizeLabel), scroll to read them all").font(.ui(.caption)).foregroundStyle(.textSecondary)
                    }
                }
            }
        }
        .padding(theme.spacing.m)
        .wash(radius: theme.radius.control, opacity: 0.06)
        .onChange(of: preview) { expanded = false }  // the next request, or another option's preview
    }

    private func text(_ s: String) -> some View {
        Text(s)
            .font(.uiMono(size: theme.type.uiSmall))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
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
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.textSecondary))
                    .frame(width: theme.controls.icon)
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text(label).font(.ui(.callout))
                    if let detail { Text(detail).font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, theme.spacing.xs).padding(.horizontal, theme.spacing.xs)
            .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                .fill(Color.primary.opacity(hovering ? Wash.hover : 0)))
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
