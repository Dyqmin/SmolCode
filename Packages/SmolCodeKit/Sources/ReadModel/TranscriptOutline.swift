import AppCore
import Foundation

/// One step inside a tool run: a tool call, a stretch of thinking, or an event the CLI injected.
public struct ToolStep: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case tool
        /// A thinking-only assistant line (`callOffset`). It joins the run instead of breaking it.
        case thinking
        /// A user-role line the CLI injected (`callOffset`): a background task finishing, a subagent's
        /// hand-back. `label` says what happened.
        case event(label: String)
    }
    public var kind: Kind = .tool
    public var name: String
    /// What the call does, whatever the harness calls it.
    public var toolKind: ToolKind
    public var toolUseID: String?
    /// Offset of the assistant line holding the `tool_use` block.
    public var callOffset: ByteOffset
    /// Offset of the user line holding the matching `tool_result`, once it arrived.
    public var resultOffset: ByteOffset?
    public var isError: Bool

    public init(kind: Kind = .tool, name: String, toolKind: ToolKind? = nil, toolUseID: String? = nil, callOffset: ByteOffset,
                resultOffset: ByteOffset? = nil, isError: Bool = false) {
        self.kind = kind
        self.name = name
        self.toolKind = toolKind ?? .ofClaudeTool(name)
        self.toolUseID = toolUseID
        self.callOffset = callOffset
        self.resultOffset = resultOffset
        self.isError = isError
    }
}

/// One row of the transcript, built from metadata only. The content is decoded when the row is displayed
/// (`TranscriptFileReader.entry(at:)` for each offset), so memory follows what's on screen.
public enum TranscriptRow: Sendable, Equatable, Identifiable {
    case prompt(uuid: String?, offset: ByteOffset)
    /// The text and thinking blocks of one API message (several lines share `message.id`).
    case assistantMessage(messageID: String, offsets: [ByteOffset])
    /// Consecutive tool calls, collapsed into one step. A failing step is always its own run with
    /// `hasError`, so errors never collapse.
    case toolRun(steps: [ToolStep], hasError: Bool)
    case compaction(offset: ByteOffset, trigger: String?, preTokens: Int?)
    /// The summary after a compaction (collapsed by default).
    case compactSummary(offset: ByteOffset)
    case unsupported(offset: ByteOffset, type: String?)
    /// A visual the agent drew with the desktop app's `visualize` tool (ADR 0053): its own row, after the run.
    case visual(offset: ByteOffset, toolUseID: String)
    /// Shell commands run with the TUI's `!` (its input line, then its output line) or a message that is only
    /// shell blocks (ADR 0068). Not a prompt: it doesn't count for rewind or forks.
    case shell(offsets: [ByteOffset])
    /// The user stopped the turn here (the CLI's `[Request interrupted by user]` line). Not a prompt.
    case stopped(offset: ByteOffset)
    /// A goal goes on by itself with another turn (ADR 0226). Not a prompt.
    case goalTurn(offset: ByteOffset, GoalTurn)
    /// What a slash command run in the TUI printed (`<local-command-stdout>`), under its prompt. Not a prompt.
    case commandOutput(offset: ByteOffset)
    /// Calls that changed the Task list (ADR 0104), one after another: shown as the list, not as steps. Only the
    /// newest Task list row of the transcript (`isLatest`) shows every item; earlier ones show a one-line summary.
    case taskList(calls: [TaskListCall], isLatest: Bool)
    /// An AskUserQuestion call (ADR 0107): its own row, listing the questions and the answers once they arrive.
    case question(step: ToolStep)
    /// The desktop app's `wrap_up` (ADR 0143): what the turn leaves the user. Only the latest turn's shows, as a
    /// card at its end (`TranscriptModel`).
    case nextStep(step: ToolStep)
    /// A `start_session` call (ADR 0205): the card that offers a nested Session, or the row of the one it started. What
    /// it shows is the app's to know; the row only holds the call.
    case nestedSession(step: ToolStep)

    /// A message the user sent: a prompt, or a message of only shell blocks (counted alike when matching a sent
    /// prompt to its row).
    public var isPromptLike: Bool {
        switch self {
        case .prompt, .shell: true
        default: false
        }
    }

    /// Stable identity: the offset of the row's first line.
    public var id: ByteOffset { firstOffset }

    public var firstOffset: ByteOffset {
        switch self {
        case .prompt(_, let o), .compaction(let o, _, _), .compactSummary(let o), .unsupported(let o, _), .visual(let o, _),
             .stopped(let o), .goalTurn(let o, _), .commandOutput(let o): o
        case .assistantMessage(_, let offsets), .shell(let offsets): offsets[0]
        case .toolRun(let steps, _): steps[0].callOffset
        case .taskList(let calls, _): calls[0].callOffset
        case .question(let step), .nextStep(let step), .nestedSession(let step): step.callOffset
        }
    }

    /// Every line offset the row needs decoded to render.
    public var offsets: [ByteOffset] {
        switch self {
        case .prompt(_, let o), .compaction(let o, _, _), .compactSummary(let o), .unsupported(let o, _), .visual(let o, _),
             .stopped(let o), .goalTurn(let o, _), .commandOutput(let o): [o]
        case .assistantMessage(_, let offsets), .shell(let offsets): offsets
        case .toolRun(let steps, _): steps.flatMap { [$0.callOffset] + ($0.resultOffset.map { [$0] } ?? []) }
        case .taskList(let calls, _): calls.flatMap { [$0.callOffset] + ($0.resultOffset.map { [$0] } ?? []) }
        case .question(let step), .nextStep(let step), .nestedSession(let step): [step.callOffset] + (step.resultOffset.map { [$0] } ?? [])
        }
    }
}

/// How a goal went on.
public enum GoalTurn: Sendable, Equatable, Hashable {
    case turn
    /// The user started it again.
    case resumed
    /// The harness says why it isn't met yet, from this character of the line's text.
    case note(start: Int)
}

/// Groups metadata into rows, incrementally: call `append` with new entries as the file grows.
///
/// - Grouping by `message.id`; identity by `uuid` (read-model.md).
/// - One tool run per stretch between agent prose and prompts: thinking and CLI events (a background task
///   finishing, a subagent's hand-back) join the run instead of breaking it. A failing step stays in its run,
///   like the desktop app (ADR 0043); `splitErrors` (a debug setting) splits it out, expanded, instead.
/// - Sidechain lines, meta prompts and entries with no row (titles, hooks) are skipped.
/// - Only the current branch is shown: a user line whose `parentUuid` isn't the previous line starts a new branch
///   (a rewind or an edit, cli-facts "Rewind"), and the rows after its parent are dropped (ADR 0059).
public struct TranscriptOutlineBuilder: Sendable {
    public private(set) var rows: [TranscriptRow] = []
    /// How far the builder has consumed the file.
    public var readOffset: ByteOffset = 0
    public var includeUnsupported: Bool
    /// Debug: split each failing step out into its own run, marked as failed and always expanded (ADR 0043).
    public var splitErrors: Bool

    /// Lines read so far of the last few API messages (the CLI writes one line per content block, in order, as
    /// each block ends). The app hides a streaming reply's blocks once their lines are here.
    public private(set) var recentMessageLines: [String: Int] = [:]
    private var recentMessageOrder: [String] = []
    /// What each prompt and reply shows, by the offset of its line in the file: its row's height is estimated from it until
    /// it's decoded.
    public private(set) var shapes: [ByteOffset: RowShape] = [:]

    /// The goal set last: which one, and its objective.
    private var goal: (id: String?, objective: String)?
    /// The last prompt was `/goal`: what it printed says the same again.
    private var goalPrinted = false

    /// Index in `rows` of the open tool run, if the last row is one.
    private var openRun: Int?
    /// tool_use ID → (row index, step index), to attach results.
    private var pendingResults: [String: (Int, Int)] = [:]
    /// The uuid of the last main-chain line, and every main-chain line's offset by uuid hash (branch detection).
    private var tip: String?
    private var lineOffsets: [Int: ByteOffset] = [:]
    /// Every Task list call so far, in order: a Task list row's list is these folded up to its last call.
    public private(set) var taskListCalls: [TaskListCall] = []
    /// tool_use ID → (row index, call index), for Task list calls waiting for their result.
    private var pendingTaskListResults: [String: (Int, Int)] = [:]
    /// Index in `rows` of the newest Task list row.
    private var latestTaskList: Int?
    /// Between a Codex fork's first line and its first own turn (ADR 0211).
    private var forkStarts = false
    /// The last count of what fills the context (Codex), and the one a compaction began at: Codex counts again before
    /// the line that marks it.
    private var contextTokens: Int?
    private var tokensBeforeCompaction: Int?
    /// The pull requests the CLI linked to the Session (`pr-link` lines), first seen first (ADR 0153).
    public private(set) var pullRequests: [PullRequestRef] = []
    /// Every edit in the file, those a rewind left behind too: the Changes tab lists them without reading the file again.
    public private(set) var edits = FileChanges.Lines()

    public init(includeUnsupported: Bool = false, splitErrors: Bool = false) {
        self.includeUnsupported = includeUnsupported
        self.splitErrors = splitErrors
    }

    /// The offset of the main-chain line with this uuid, if it was read: where a fork that keeps the conversation up
    /// to that line cuts it (ADR 0176).
    public func offset(ofLine uuid: String) -> ByteOffset? {
        lineOffsets[uuid.hashValue]
    }

    public mutating func append(_ m: EntryMetadata) {
        if m.isSidechain { return }
        edits.note(m)
        if let uuid = m.uuid {
            // A user line (not a tool result) that doesn't follow the previous line branches off its parent:
            // the CLI's rewind and edit leave the old branch in the file (cli-facts, "Rewind").
            if m.type == "user", !m.isToolResult, !m.isQueuedPrompt, let parent = m.parentUuid, parent != tip,
               let cut = lineOffsets[parent.hashValue] {
                cutAfter(cut)
            }
            lineOffsets[uuid.hashValue] = m.offset
            tip = uuid
        }
        if m.type == "codex:session_meta" { forkStarts = !rows.isEmpty } else if m.type == "codex:turn_context" { forkStarts = false }
        if let fill = m.contextFill { contextTokens = fill.tokens }
        if appendGoal(m) { return }
        switch m.type {
        case "codex:compacted":
            tokensBeforeCompaction = contextTokens
        case "user":
            if m.isToolResult {
                for head in m.blocks where head.type == "tool_result" {
                    if attachTaskListResult(head, offset: m.offset) { continue }
                    attachResult(head, offset: m.offset)
                }
            } else if m.isInterruptMarker, forkStarts {
                break  // Codex marks the turn a fork was cut in; nobody stopped it
            } else if m.isInterruptMarker {
                closeRun()
                rows.append(.stopped(offset: m.offset))
            } else if m.isCommandOutput, !m.isMeta {
                // A local command's output; one that printed nothing has no row.
                if SlashCommandText.output(m.promptText ?? "")?.isEmpty == false {
                    closeRun()
                    rows.append(.commandOutput(offset: m.offset))
                }
            } else if m.isCompactSummary {
                closeRun()
                rows.append(.compactSummary(offset: m.offset))
            } else if m.isRealPrompt, let text = m.promptText, ShellBlocks.isOnlyShell(text) {
                closeRun()
                // The TUI's output line joins its input line.
                if !text.hasPrefix("<bash-input>"), case .shell(let offsets)? = rows.last {
                    rows[rows.count - 1] = .shell(offsets: offsets + [m.offset])
                } else {
                    rows.append(.shell(offsets: [m.offset]))
                }
            } else if m.isRealPrompt {
                closeRun()
                rows.append(.prompt(uuid: m.uuid, offset: m.offset))
                var shape = RowShape(prompt: m.promptText ?? "")
                shape.hasImages = m.blocks.contains { $0.type == "image" }
                shapes[m.offset] = shape
            } else if m.isCLIEvent {
                let event = CLIEvent(m.promptText ?? "", originKind: m.originKind)
                appendStep(ToolStep(kind: .event(label: event.label), name: event.name, toolUseID: nil,
                                    callOffset: m.offset, resultOffset: m.offset, isError: event.failed))
                if event.failed, splitErrors { splitError(at: openRun!) }
            }
        case "assistant" where !m.isFiller:
            appendAssistant(m)
        case "pr-link":
            if let pr = m.pullRequest, !pullRequests.contains(pr) { pullRequests.append(pr) }
        case "system" where m.subtype == "compact_boundary":
            closeRun()
            rows.append(.compaction(offset: m.offset, trigger: nil, preTokens: m.tokensBeforeCompaction ?? tokensBeforeCompaction))
            tokensBeforeCompaction = nil
        default:
            break
        }
    }

    /// Lines about a goal. True when there's nothing more to a line.
    private mutating func appendGoal(_ m: EntryMetadata) -> Bool {
        func turn(_ kind: GoalTurn) {
            // One line for each start: a goal's first turn follows its prompt, and going on starts a turn too.
            switch rows.last {
            case .goalTurn where kind == .turn: return
            case .prompt where kind == .turn: return
            default: break
            }
            closeRun()
            rows.append(.goalTurn(offset: m.offset, kind))
        }
        switch m.goal {
        case .turn?:
            turn(.turn)
            return true
        case .active(let id, let objective)?:
            defer { goal = (id, objective) }
            guard let goal, goal == (id, objective) else { return false }
            turn(.resumed)
            return true
        case nil: break
        }
        guard m.type == "user", !m.isToolResult, let text = m.promptText else { return false }
        if let goal, let reason = GoalFeedback.reason(text, objective: goal.objective) {
            turn(.note(start: text.count - reason.count))
            return true
        }
        if m.isCommandOutput { return goalPrinted }
        guard m.isRealPrompt else { return false }
        goalPrinted = text == "/goal" || text.hasPrefix("/goal ")
        guard goalPrinted else { return false }
        let objective = text.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        // How the app pauses one: the user stopped it, and sees that.
        if objective == "clear" { return true }
        if !objective.isEmpty {
            defer { goal = (nil, objective) }
            if let goal, goal == (nil, objective) { turn(.resumed); return true }
        }
        return false
    }

    public mutating func appendUnsupported(_ u: UnsupportedLine) {
        guard includeUnsupported else { return }
        closeRun()
        rows.append(.unsupported(offset: u.offset, type: u.type))
    }

    private mutating func appendAssistant(_ m: EntryMetadata) {
        if let id = m.messageID {
            if recentMessageLines[id] == nil {
                recentMessageOrder.append(id)
                if recentMessageOrder.count > 16 { recentMessageLines[recentMessageOrder.removeFirst()] = nil }
            }
            recentMessageLines[id, default: 0] += 1
        }
        let hasText = m.blocks.contains { $0.type == "text" }
        // Thinking without text (the CLI's default, cli-facts.md) has nothing to show: no step, like the desktop app.
        let hasThinking = m.blocks.contains { $0.type == "thinking" && !$0.isEmptyThinking }
        let tools = m.blocks.filter { $0.type == "tool_use" }
        // Thinking on its own joins the tool run; with text it stays part of the message.
        let prose = hasText
        if hasThinking && !hasText {
            appendStep(ToolStep(kind: .thinking, name: "Thinking", toolUseID: nil, callOffset: m.offset,
                                resultOffset: m.offset, isError: false))
        }
        if prose {
            var shape = RowShape()
            for block in m.blocks { if let text = block.text { shape.text += TextShape(text) } }
            shapes[m.offset] = shape
            let id = m.messageID ?? "line-\(m.offset)"
            if case .assistantMessage(let last, var offsets)? = rows.last, last == id, openRun == nil {
                offsets.append(m.offset)
                rows[rows.count - 1] = .assistantMessage(messageID: id, offsets: offsets)
            } else {
                closeRun()
                rows.append(.assistantMessage(messageID: id, offsets: [m.offset]))
            }
        }
        for head in tools {
            // A visual is shown, not summarized: it closes the run and gets a row of its own.
            if head.toolName == Visuals.showWidget, let id = head.toolUseID {
                closeRun()
                rows.append(.visual(offset: m.offset, toolUseID: id))
                continue
            }
            // A question is shown with its answers (ADR 0107): it closes the run, like a visual.
            if head.toolName == Questions.toolName {
                closeRun()
                rows.append(.question(step: ToolStep(name: Questions.toolName, toolUseID: head.toolUseID, callOffset: m.offset)))
                if let id = head.toolUseID { pendingResults[id] = (rows.count - 1, 0) }
                continue
            }
            // A next step is a card at the end of the turn, not a step (ADR 0143).
            if NextSteps.isNextStepTool(head.toolName) {
                closeRun()
                rows.append(.nextStep(step: ToolStep(name: head.toolName ?? "", toolUseID: head.toolUseID, callOffset: m.offset)))
                if let id = head.toolUseID { pendingResults[id] = (rows.count - 1, 0) }
                continue
            }
            // A nested Session is a card or a row of its own (ADR 0205).
            if NestedSessions.isStartTool(head.toolName) {
                closeRun()
                rows.append(.nestedSession(step: ToolStep(name: head.toolName ?? "", toolUseID: head.toolUseID, callOffset: m.offset)))
                if let id = head.toolUseID { pendingResults[id] = (rows.count - 1, 0) }
                continue
            }
            // A Task list change is shown as the list (ADR 0104): it closes the run, and calls in a row share one row.
            if TaskLists.isTaskListTool(head.toolName) {
                appendTaskListCall(TaskListCall(name: head.toolName ?? "", toolUseID: head.toolUseID, callOffset: m.offset))
                continue
            }
            let step = ToolStep(name: head.toolName ?? "tool", toolKind: head.toolKind, toolUseID: head.toolUseID, callOffset: m.offset,
                                resultOffset: nil, isError: false)
            let (run, index) = appendStep(step)
            if let id = head.toolUseID { pendingResults[id] = (run, index) }
        }
        if !prose && tools.isEmpty, m.blocks.contains(where: { !["text", "thinking", "tool_use"].contains($0.type) }) {
            // Only unknown blocks: show the line as an assistant message so nothing silently disappears.
            closeRun()
            rows.append(.assistantMessage(messageID: m.messageID ?? "line-\(m.offset)", offsets: [m.offset]))
        }
    }

    /// Adds a step to the open run, or opens one. Returns (row index, step index).
    @discardableResult
    private mutating func appendStep(_ step: ToolStep) -> (Int, Int) {
        if let run = openRun, case .toolRun(var steps, let err) = rows[run] {
            steps.append(step)
            rows[run] = .toolRun(steps: steps, hasError: err)
            return (run, steps.count - 1)
        }
        rows.append(.toolRun(steps: [step], hasError: false))
        openRun = rows.count - 1
        return (rows.count - 1, 0)
    }

    private mutating func attachResult(_ head: BlockHead, offset: ByteOffset) {
        guard let id = head.toolUseID, let (rowIndex, stepIndex) = pendingResults.removeValue(forKey: id) else { return }
        if case .question(var step) = rows[rowIndex] {
            step.resultOffset = offset
            step.isError = head.isError
            rows[rowIndex] = .question(step: step)
            return
        }
        if case .nextStep(var step) = rows[rowIndex] {
            step.resultOffset = offset
            step.isError = head.isError
            rows[rowIndex] = .nextStep(step: step)
            return
        }
        if case .nestedSession(var step) = rows[rowIndex] {
            step.resultOffset = offset
            step.isError = head.isError
            rows[rowIndex] = .nestedSession(step: step)
            return
        }
        guard case .toolRun(var steps, let hadError) = rows[rowIndex] else { return }
        steps[stepIndex].resultOffset = offset
        steps[stepIndex].isError = head.isError
        rows[rowIndex] = .toolRun(steps: steps, hasError: hadError)
        // Failures stay in the group (the step shows it failed when expanded), unless debugging (ADR 0043).
        if head.isError, splitErrors { splitError(at: rowIndex, step: stepIndex) }
    }

    /// Debug (`splitErrors`): splits the failing step (the last one by default) out into its own run.
    private mutating func splitError(at rowIndex: Int, step: Int? = nil) {
        guard case .toolRun(let steps, _) = rows[rowIndex] else { return }
        let stepIndex = step ?? steps.count - 1
        let failing = steps[stepIndex]
        let before = Array(steps[..<stepIndex])
        let after = Array(steps[(stepIndex + 1)...])
        var replacement: [TranscriptRow] = []
        if !before.isEmpty { replacement.append(.toolRun(steps: before, hasError: false)) }
        replacement.append(.toolRun(steps: [failing], hasError: true))
        if !after.isEmpty { replacement.append(.toolRun(steps: after, hasError: false)) }
        rows.replaceSubrange(rowIndex...rowIndex, with: replacement)
        // Re-point pending results and the open run at the shifted rows.
        let shift = replacement.count - 1
        for (key, (r, s)) in pendingResults {
            if r > rowIndex { pendingResults[key] = (r + shift, s) }
            else if r == rowIndex { pendingResults[key] = s < stepIndex ? (rowIndex, s) : (rowIndex + replacement.count - 1, s - stepIndex - 1) }
        }
        for (key, (r, c)) in pendingTaskListResults where r > rowIndex { pendingTaskListResults[key] = (r + shift, c) }
        if let latest = latestTaskList, latest > rowIndex { latestTaskList = latest + shift }
        if let run = openRun {
            if run > rowIndex { openRun = run + shift }
            else if run == rowIndex { openRun = after.isEmpty ? nil : rowIndex + replacement.count - 1 }
        }
    }

    private mutating func closeRun() { openRun = nil }

    private mutating func appendTaskListCall(_ call: TaskListCall) {
        taskListCalls.append(call)
        let index: (Int, Int)
        if openRun == nil, case .taskList(var calls, let latest)? = rows.last {
            calls.append(call)
            rows[rows.count - 1] = .taskList(calls: calls, isLatest: latest)
            index = (rows.count - 1, calls.count - 1)
        } else {
            closeRun()
            if let previous = latestTaskList, case .taskList(let calls, _) = rows[previous] {
                rows[previous] = .taskList(calls: calls, isLatest: false)
            }
            rows.append(.taskList(calls: [call], isLatest: true))
            latestTaskList = rows.count - 1
            index = (rows.count - 1, 0)
        }
        if let id = call.toolUseID { pendingTaskListResults[id] = index }
    }

    /// Attaches a Task list call's result. False when the result belongs to another call.
    private mutating func attachTaskListResult(_ head: BlockHead, offset: ByteOffset) -> Bool {
        guard let id = head.toolUseID, let (rowIndex, callIndex) = pendingTaskListResults.removeValue(forKey: id) else { return false }
        if case .taskList(var calls, let latest) = rows[rowIndex] {
            calls[callIndex].resultOffset = offset
            calls[callIndex].isError = head.isError
            rows[rowIndex] = .taskList(calls: calls, isLatest: latest)
        }
        if let i = taskListCalls.lastIndex(where: { $0.toolUseID == id }) {
            taskListCalls[i].resultOffset = offset
            taskListCalls[i].isError = head.isError
        }
        return true
    }

    /// Drops everything after the line at `cut` (the old branch): whole rows, and the lines of a row that
    /// straddles it.
    private mutating func cutAfter(_ cut: ByteOffset) {
        var kept: [TranscriptRow] = []
        for row in rows {
            guard row.firstOffset <= cut else { break }
            switch row {
            case .assistantMessage(let id, let offsets):
                kept.append(.assistantMessage(messageID: id, offsets: offsets.filter { $0 <= cut }))
            case .toolRun(var steps, let err):
                steps = steps.filter { $0.callOffset <= cut }.map { s in
                    var s = s
                    if let r = s.resultOffset, r > cut { s.resultOffset = nil; s.isError = false }
                    return s
                }
                kept.append(.toolRun(steps: steps, hasError: err && steps.contains { $0.isError }))
            case .question(var step):
                if let r = step.resultOffset, r > cut { step.resultOffset = nil; step.isError = false }
                kept.append(.question(step: step))
            case .nextStep(var step):
                if let r = step.resultOffset, r > cut { step.resultOffset = nil; step.isError = false }
                kept.append(.nextStep(step: step))
            case .nestedSession(var step):
                if let result = step.resultOffset, result > cut { step.resultOffset = nil; step.isError = false }
                kept.append(.nestedSession(step: step))
            case .taskList(let calls, _):
                kept.append(.taskList(calls: calls.filter { $0.callOffset <= cut }.map { c in
                    var c = c
                    if let r = c.resultOffset, r > cut { c.resultOffset = nil; c.isError = false }
                    return c
                }, isLatest: false))
            default:
                kept.append(row)
            }
        }
        rows = kept
        openRun = nil
        pendingResults = pendingResults.filter { $0.value.0 < rows.count }
        taskListCalls = taskListCalls.filter { $0.callOffset <= cut }.map { c in
            var c = c
            if let r = c.resultOffset, r > cut { c.resultOffset = nil; c.isError = false }
            return c
        }
        let waiting = Set(taskListCalls.filter { $0.resultOffset == nil }.compactMap(\.toolUseID))
        pendingTaskListResults = pendingTaskListResults.filter { waiting.contains($0.key) && $0.value.0 < rows.count }
        latestTaskList = rows.lastIndex { if case .taskList = $0 { true } else { false } }
        if let i = latestTaskList, case .taskList(let calls, _) = rows[i] { rows[i] = .taskList(calls: calls, isLatest: true) }
    }
}

/// AskUserQuestion: Claude's multiple-choice questions (cli-facts, "Answered questions").
public enum Questions {
    public static let toolName = "AskUserQuestion"

    /// The answers in a result's text, for a line without `toolUseResult`: `"<question>"="<answer>"`, each
    /// followed by ". ", ", ", " selected preview:" or the end.
    public static func answers(in text: String, questions: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for q in questions {
            guard let start = text.range(of: "\"\(q)\"=\"") else { continue }
            let rest = text[start.upperBound...]
            var end = rest.endIndex
            for stop in ["\" selected preview:", "\". ", "\", \"", "\"."] {
                if let r = rest.range(of: stop), r.lowerBound < end { end = r.lowerBound }
            }
            if end == rest.endIndex, rest.hasSuffix("\"") { end = rest.index(before: rest.endIndex) }
            out[q] = String(rest[..<end])
        }
        return out
    }
}

/// The desktop app's built-in `visualize` MCP server (cli-facts, "Visuals"): `read_me` loads its drawing
/// guidelines, `show_widget` draws an SVG or HTML widget inline.
public enum Visuals {
    public static let showWidget = "mcp__visualize__show_widget"
    public static let readMe = "mcp__visualize__read_me"
}

/// A user-role line the CLI injected, reduced to what the tool run shows (cli-facts, "user").
public struct CLIEvent: Sendable, Equatable {
    /// Short step name ("Background task", "Subagent report").
    public var name: String
    /// Lower-case phrase for the run's summary ("finished a background command").
    public var label: String
    /// The `<summary>` of a task notification, if any.
    public var summary: String?
    public var failed: Bool

    public init(_ text: String, originKind: String?) {
        func tag(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
            else { return nil }
            return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        summary = tag("summary")
        let status = tag("status")
        failed = status == "failed" || status == "killed"
        if NestedSessions.isNote(text) {
            name = "Nested Session"
            label = "heard from a nested Session"
            return
        }
        switch originKind {
        case "task-notification" where summary?.hasPrefix("Agent ") == true:
            name = "Subagent"
            label = failed ? "a subagent failed" : "a subagent finished"
        case "task-notification":
            name = "Background task"
            label = failed ? "a background command failed" : "finished a background command"
        case "peer":
            name = "Subagent report"
            label = "got a subagent's report"
        default:
            name = "Note"
            label = "got a system note"
        }
    }
}

/// Summary of a tool run for its collapsed row, in the order things happened: "Ran 3 commands, read 2 files,
/// finished a background command". Thinking and the desktop app's own turn tools (`mcp__ccd_*`) are left
/// out; a run of thinking only reads "Thinking".
public enum ToolRunSummary {
    /// Tools the official desktop app adds to every turn (`update_plan`, `wrap_up`, …). Its UI hides them too.
    static func isHidden(_ name: String) -> Bool { name.hasPrefix("mcp__ccd_") }
    public static func isHiddenStep(_ name: String) -> Bool { isHidden(name) }

    /// `markFailures` adds "✗" when a step failed (debug split runs only; ADR 0043).
    /// `oneEdit` replaces "edited a file" when the run edited exactly one file ("edited app-routes.ts", ADR 0151).
    public static func text(for steps: [ToolStep], markFailures: Bool = false, oneEdit: String? = nil) -> String {
        var counts: [(String, Int)] = []
        func add(_ key: String) {
            if let i = counts.firstIndex(where: { $0.0 == key }) { counts[i].1 += 1 } else { counts.append((key, 1)) }
        }
        for s in steps {
            switch s.kind {
            case .thinking: continue
            case .event(let label): add("event:" + label)
            case .tool:
                if isHidden(s.name) { continue }
                switch s.name {
                case "WebSearch": add("websearch")
                case "Task", "Agent": add("agent")
                case "Skill": add("skill")
                case Visuals.readMe: add("visualGuide")
                case AppToolNames.messageSession: add("message")
                case AppToolNames.dismissTask: add("dismiss")
                case AppToolNames.getStatus: add("pullRequest")
                default:
                    switch s.toolKind {
                    case .read: add("read")
                    case .edit: add("edited")
                    case .delete: add("deleted")
                    case .execute: add("ran")
                    case .search: add("searched")
                    case .fetch: add("fetched")
                    case .move, .think, .switchMode, .other: add(s.name)
                    }
                }
            }
        }
        func n(_ count: Int, _ one: String, _ many: String) -> String { count == 1 ? one : "\(count) \(many)" }
        let parts = counts.enumerated().map { index, pair -> String in
            let (key, c) = pair
            let phrase: String = switch key {
            case "read": "read " + n(c, "a file", "files")
            case "edited": c == 1 && oneEdit != nil ? oneEdit! : "edited " + n(c, "a file", "files")
            case "deleted": "deleted " + n(c, "a file", "files")
            case "ran": "ran " + n(c, "a command", "commands")
            case "searched": c == 1 ? "searched the code" : "searched the code \(c) times"
            case "fetched": "fetched " + n(c, "a page", "pages")
            case "websearch": c == 1 ? "searched the web" : "searched the web \(c) times"
            case "agent": "started " + n(c, "a subagent", "subagents")
            case "skill": "ran " + n(c, "a skill", "skills")
            case "visualGuide": "read visual guidelines"
            case "message": "sent " + n(c, "a message to a nested Session", "messages to nested Sessions")
            case "dismiss": "withdrew " + n(c, "a suggestion", "suggestions")
            case "pullRequest": "checked the pull request"
            case let k where k.hasPrefix("event:"): String(k.dropFirst(6)) + (c > 1 ? " (\(c)×)" : "")
            default: "used \(toolDisplayName(key))" + (c > 1 ? " \(c)×" : "")
            }
            return index == 0 ? phrase.prefix(1).uppercased() + phrase.dropFirst() : phrase
        }
        guard !parts.isEmpty else {
            if steps.contains(where: { if case .thinking = $0.kind { true } else { false } }) { return "Thinking" }
            return "Updated the plan"  // only the desktop app's turn tools
        }
        let pending = steps.contains { if case .tool = $0.kind { $0.resultOffset == nil } else { false } }
        let failed = markFailures && steps.contains { $0.isError }
        return parts.joined(separator: ", ") + (failed ? " ✗" : pending ? " …" : "")
    }

    /// `mcp__server__tool` reads as "tool (server)"; other names are kept.
    static func toolDisplayName(_ name: String) -> String {
        let parts = name.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return name }
        return "\(parts[2...].joined(separator: "__")) (\(parts[1]))"
    }
}

extension TranscriptFileReader {
    /// Builds (or extends) an outline from `builder.readOffset` to the end of the file, streaming.
    public func extendOutline(_ builder: inout TranscriptOutlineBuilder) throws {
        var b = builder
        b.readOffset = try forEachMetadata(from: b.readOffset, { b.append($0) }, unsupported: { b.appendUnsupported($0) })
        builder = b
    }
}

extension TranscriptOutlineBuilder {
    /// Estimate retained storage, including spare capacity and the steps hidden in collapsed runs.
    /// A large tool result itself costs nothing here. Allow space for heap strings and dictionary buckets.
    package var estimatedBytes: Int {
        func string(_ value: String?) -> Int { value.map { $0.utf8.count + 32 } ?? 0 }
        func step(_ s: ToolStep) -> Int {
            var bytes = string(s.name) + string(s.toolUseID)
            if case .event(let label) = s.kind { bytes += string(label) }
            return bytes
        }
        var bytes = 4096 + rows.capacity * MemoryLayout<TranscriptRow>.stride
        bytes += lineOffsets.capacity * 32 + shapes.capacity * (MemoryLayout<RowShape>.stride + 16)
        bytes += (pendingResults.capacity + pendingTaskListResults.capacity) * 64
        bytes += string(goal?.objective) + string(goal?.id) + string(tip)
        for id in recentMessageOrder { bytes += string(id) }
        for row in rows {
            switch row {
            case .prompt(let id, _), .unsupported(_, let id):
                bytes += string(id)
            case .assistantMessage(let id, let offsets):
                bytes += string(id) + offsets.capacity * MemoryLayout<ByteOffset>.stride
            case .visual(_, let id): bytes += string(id)
            case .shell(let offsets): bytes += offsets.capacity * MemoryLayout<ByteOffset>.stride
            case .toolRun(let steps, _):
                bytes += steps.capacity * MemoryLayout<ToolStep>.stride
                for s in steps { bytes += step(s) }
            case .question(let s), .nextStep(let s), .nestedSession(let s): bytes += step(s)
            case .taskList(let calls, _): bytes += calls.capacity * MemoryLayout<TaskListCall>.stride
            default: break
            }
        }
        bytes += taskListCalls.capacity * MemoryLayout<TaskListCall>.stride
        for call in taskListCalls { bytes += string(call.name) + string(call.toolUseID) }
        bytes += edits.offsets.capacity * MemoryLayout<ByteOffset>.stride
        for id in edits.failed { bytes += string(id) }
        bytes += pullRequests.capacity * MemoryLayout<PullRequestRef>.stride
        for pr in pullRequests { bytes += string(pr.url) + string(pr.repository) }
        return bytes
    }
}
