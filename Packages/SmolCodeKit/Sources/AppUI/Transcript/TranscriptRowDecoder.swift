import AppCore
import Foundation
import ReadModel

/// What a row shows once decoded. Built only for rows near the visible range.
enum RowContent: Sendable, Equatable {
    /// `images`: the prompt's images as thumbnails (ADR 0170).
    case prompt(text: String, timestamp: Date?, images: [ShownImage] = [])
    case assistant(blocks: [MarkdownBlock], thinking: String?, unsupportedBlocks: [String])
    case toolRun(summary: String, steps: [StepContent], hasError: Bool)
    case compaction(trigger: String?, preTokens: Int?)
    case compactSummary(text: String)
    case unsupported(type: String?, raw: String)
    /// A `visualize` widget (ADR 0053).
    case visual(title: String, code: String)
    /// Shell commands from the TUI's `!` (ADR 0068).
    case shell(runs: [ShellRun])
    /// The user stopped the turn here.
    case stopped
    /// A goal went on by itself; `text`: what there is to say about it.
    case goalTurn(text: String?)
    /// What a slash command run in the TUI printed, under its prompt.
    case commandOutput(text: String)
    /// The Task list after the row's calls (ADR 0104).
    case taskList(TaskList)
    /// AskUserQuestion's questions and the answers given (ADR 0107). `answered` is false when the user skipped,
    /// declined or stopped it, or its result hasn't arrived.
    case question(items: [QuestionItem], answered: Bool)
    /// The card a turn ends with (ADR 0143): the recap, and the question with its answers.
    case nextStep(NextStep)
    /// A `start_session` call (ADR 0205). What it shows comes from the app (`NestedCard`); `title` is the call's own.
    case nestedSession(title: String)

    struct QuestionItem: Sendable, Equatable {
        var question: String
        var answer: String?
    }
    case missing

    struct StepContent: Sendable, Equatable {
        /// Tool calls show "Show result"; thinking and CLI events show their text with "Show".
        var isToolCall = true
        var name: String
        /// The one input field worth showing (command, file path, pattern, …).
        var detail: String
        var result: String?
        var isError: Bool
        /// Set for Edit / MultiEdit / Write: the step can open its file in the Changes view.
        var changedFile: String? = nil
        /// How a call ended that the user stopped or refused (not a failure): shown instead of the CLI's text.
        var stop: Interruption.ToolStop? = nil
        /// The call's own `description` ("Switch to master and pull"): the running step's line (ADR 0105).
        var activity: String? = nil
        /// When the call was written: the running step's timer.
        var startedAt: Date? = nil
        /// An edit's lines added and removed, for the group's title (ADR 0151). Zero for other steps.
        var added = 0
        var removed = 0
        /// A Write that made a new file ("File created…" result): the title says "Created".
        var created = false
        /// Images in the result (a Read of an image, a screenshot; ADR 0170), without thumbnails until shown.
        var images: [ShownImage] = []
    }
}

extension RowContent {
    /// Roughly what it holds in memory: what can be large (text, a step's result, thumbnails), and a little for the rest.
    var estimatedBytes: Int {
        // An attributed text holds several times its characters: each run has its attributes.
        func size(_ a: AttributedString) -> Int { 4 * a.utf8.count + 200 }
        return switch self {
        case .prompt(let text, _, let images): 200 + text.utf8.count + images.reduce(0) { $0 + $1.estimatedBytes }
        case .assistant(let blocks, let thinking, _):
            blocks.reduce(200 + (thinking?.utf8.count ?? 0)) { sum, block in
                let content = switch block {
                case .paragraph(let a), .heading(_, let a), .listItem(_, _, let a), .quote(let a): size(a)
                case .code(_, let text, let highlighted): text.utf8.count + (highlighted.map(size) ?? 0)
                case .table(let header, let rows): header.reduce(0) { $0 + size($1) } + rows.joined().reduce(0) { $0 + size($1) }
                case .rule: 0
                }
                return sum + 100 + content
            }
        case .toolRun(_, let steps, _):
            steps.reduce(200) { $0 + 400 + $1.detail.utf8.count + ($1.result?.utf8.count ?? 0) + $1.images.reduce(0) { $0 + $1.estimatedBytes } }
        case .compactSummary(let text), .commandOutput(let text), .unsupported(_, let text), .visual(_, let text): 200 + text.utf8.count
        case .shell(let runs): runs.reduce(200) { $0 + 200 + "\($1)".utf8.count }
        default: 1000
        }
    }
}

/// Reads what a row shows from its lines. It knows only the row and the file: what depends on other rows (the Task list) or on the turn is
/// `TranscriptModel`'s.
enum TranscriptRowDecoder {
    static func decode(_ row: TranscriptRow, reader: TranscriptFileReader, isStopped: (String) -> Bool = { _ in false }) -> RowContent {
        func entry(_ o: ByteOffset) -> TranscriptEntry? { try? reader.entry(at: o) }
        func resultEntry(_ o: ByteOffset) -> TranscriptEntry? { try? reader.resultEntry(at: o) }
        switch row {
        case .shell(let offsets):
            let text = offsets.compactMap { o -> String? in
                if case .userPrompt(_, let t)? = entry(o) { t } else { nil }
            }.joined(separator: "\n")
            return .shell(runs: ShellBlocks.split(text).runs)
        case .prompt(_, let o):
            guard case .userPrompt(let m, let text)? = entry(o) else { return .missing }
            return .prompt(text: text, timestamp: m.timestamp,
                           images: m.imageCount > 0 ? ShownImage.ofLine(reader, at: o) : [])
        case .assistantMessage(_, let offsets):
            var text: [String] = []
            var thinking: [String] = []
            var unknown: [String] = []
            for o in offsets {
                guard case .assistant(_, let blocks)? = entry(o) else { continue }
                for b in blocks {
                    switch b {
                    case .text(let t): text.append(t)
                    case .thinking(let t) where !t.isEmpty: thinking.append(t)
                    case .unsupported(let type): unknown.append(type ?? "?")
                    default: break
                    }
                }
            }
            return .assistant(blocks: MarkdownBlocks.parse(text.joined(separator: "\n\n")),
                              thinking: thinking.isEmpty ? nil : thinking.joined(separator: "\n\n"),
                              unsupportedBlocks: unknown)
        case .toolRun(let steps, let hasError):
            let contents = steps.map { step -> RowContent.StepContent in
                switch step.kind {
                case .thinking:
                    var text: [String] = []
                    if case .assistant(_, let blocks)? = entry(step.callOffset) {
                        for case .thinking(let t) in blocks where !t.isEmpty { text.append(t) }
                    }
                    return .init(isToolCall: false, name: "Thinking", detail: "",
                                 result: text.isEmpty ? nil : String(text.joined(separator: "\n\n").prefix(20_000)), isError: false)
                case .event(let label):
                    var detail = label
                    var body: String?
                    if case .userPrompt(let m, let text)? = entry(step.callOffset) {
                        let event = CLIEvent(text, originKind: m.originKind)
                        detail = event.summary ?? label
                        body = String(NestedSessions.body(text).prefix(20_000))
                    }
                    return .init(isToolCall: false, name: step.name, detail: detail, result: body, isError: step.isError)
                case .tool:
                    break
                }
                var detail = ""
                var changedFile: String?
                var activity: String?
                var startedAt: Date?
                var added = 0, removed = 0
                if case .assistant(let m, let blocks)? = entry(step.callOffset) {
                    startedAt = m.timestamp
                    for case .toolUse(let id, let name, let input) in blocks where id == step.toolUseID || step.toolUseID == nil {
                        detail = stepDetail(step.name, input)
                        activity = input["description"]?.stringValue.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
                        if FileChanges.editToolNames.contains(name) {
                            changedFile = input["file_path"]?.stringValue
                            for (_, edit) in FileChanges.edits(name: name, id: id, input: input, offset: step.callOffset, failed: false) {
                                added += edit.lines.filter { $0.kind == .added }.count
                                removed += edit.lines.filter { $0.kind == .removed }.count
                            }
                        }
                    }
                }
                var result: String?
                var images: [ShownImage] = []
                if let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r) {
                    let match = results.first { $0.toolUseID == step.toolUseID } ?? results.first
                    result = match?.text
                    if let match, match.imageCount > 0 {
                        images = ShownImage.ofToolResult(file: reader.fileURL, offset: r, toolUseID: match.toolUseID,
                                                         count: match.imageCount)
                    }
                }
                // The CLI's rejection text speaks to the model ("STOP what you are doing…"): the user sees a quiet
                // "Stopped" or "Declined", and only what they said themselves.
                if step.isError, let r = result, let stop = Interruption.toolStop(r) ?? (step.toolUseID.map(isStopped) == true ? .stopped : nil) {
                    let note: String? = switch stop {
                    case .declined(let n): n
                    case .blocked(let reason): reason.map { "Auto mode blocked it: \($0)" }
                    case .stopped: nil
                    }
                    return .init(name: step.name, detail: detail, result: note.map { String($0.prefix(20_000)) }, isError: false,
                                 changedFile: nil, stop: stop, activity: activity, startedAt: startedAt)
                }
                return .init(name: step.name, detail: detail, result: result.map { String($0.prefix(20_000)) }, isError: step.isError,
                             changedFile: changedFile, activity: activity, startedAt: startedAt,
                             added: step.isError ? 0 : added, removed: step.isError ? 0 : removed,
                             created: step.name == "Write" && result?.hasPrefix("File created") == true, images: images)
            }
            return .toolRun(summary: title(steps, contents, markFailures: hasError), steps: contents, hasError: hasError)
        case .question(let step):
            var questions: [String] = []
            if case .assistant(_, let blocks)? = entry(step.callOffset) {
                for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                    questions = (input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
                }
            }
            var answers: [String: String] = [:]
            if !step.isError, let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r),
               let result = results.first(where: { $0.toolUseID == step.toolUseID }) {
                answers = result.answers ?? Questions.answers(in: result.text, questions: questions)
            }
            return .question(items: questions.map { RowContent.QuestionItem(question: $0, answer: answers[$0].flatMap { $0.isEmpty ? nil : $0 }) },
                             answered: !answers.isEmpty)
        case .nestedSession(let step):
            guard case .assistant(_, let blocks)? = entry(step.callOffset) else { return .missing }
            for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                return .nestedSession(title: input["title"]?.stringValue ?? "Nested Session")
            }
            return .nestedSession(title: "Nested Session")
        case .nextStep(let step):
            guard case .assistant(_, let blocks)? = entry(step.callOffset) else { return .missing }
            var result: ToolResult?
            if let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r) {
                result = results.first { $0.toolUseID == step.toolUseID }
            }
            for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                if let card = NextSteps.card(input: input, result: result) { return .nextStep(card) }
            }
            return .missing
        case .goalTurn(_, .turn): return .goalTurn(text: nil)
        case .goalTurn(_, .resumed): return .goalTurn(text: "Goal resumed")
        case .goalTurn(let o, .note(let start)):
            guard case .userPrompt(_, let text)? = entry(o) else { return .goalTurn(text: nil) }
            return .goalTurn(text: "Not yet: " + text.dropFirst(start))
        case .compaction(let o, _, let before):
            guard case .system(_, let s)? = entry(o) else { return .compaction(trigger: nil, preTokens: before) }
            return .compaction(trigger: s.compact?.trigger, preTokens: s.compact?.preTokens ?? before)
        case .compactSummary(let o):
            guard case .userPrompt(_, let text)? = entry(o) else { return .missing }
            return .compactSummary(text: text)
        case .visual(let o, let toolUseID):
            guard case .assistant(_, let blocks)? = entry(o) else { return .missing }
            for case .toolUse(let id, _, let input) in blocks where id == toolUseID {
                guard let code = input["widget_code"]?.stringValue else { break }
                return .visual(title: input["title"]?.stringValue ?? "Visual", code: code)
            }
            return .missing
        case .stopped:
            return .stopped
        case .commandOutput(let o):
            guard case .userPrompt(_, let text)? = entry(o), let out = SlashCommandText.output(text) else { return .missing }
            return .commandOutput(text: out)
        case .taskList:
            return .missing  // decoded by `content(for:)`, which knows the earlier calls
        case .unsupported(let o, let type):
            let raw = (try? reader.rawLine(at: o)).flatMap { $0 }.map { String(decoding: $0.prefix(4000), as: UTF8.self) } ?? ""
            return .unsupported(type: type, raw: raw)
        }
    }

    /// A group's title: one command reads as its description, finished ("Pulled master", ADR 0107), or as
    /// written when it failed or doesn't start with a known verb; otherwise the summary ("Ran 2 commands, …").
    static func title(_ steps: [ToolStep], _ contents: [RowContent.StepContent], markFailures: Bool) -> String {
        // One file edited reads with its name, like the desktop app (ADR 0151): "edited app-routes.ts".
        let edits = contents.filter { $0.changedFile != nil }
        let oneEdit = edits.count == 1 ? edits[0].changedFile.map { (edits[0].created ? "created " : "edited ") + ($0 as NSString).lastPathComponent } : nil
        let summary = ToolRunSummary.text(for: steps, markFailures: markFailures, oneEdit: oneEdit)
        let visible = steps.indices.filter { i in
            switch steps[i].kind {
            case .thinking: false
            case .event: true
            case .tool: !ToolRunSummary.isHiddenStep(steps[i].name)
            }
        }
        guard visible.count == 1, let i = visible.first, case .tool = steps[i].kind, steps[i].resultOffset != nil,
              let activity = contents[i].activity else { return summary }
        if contents[i].isError || contents[i].stop != nil { return activity }
        return ActivityPhrase.forms(activity)?.done ?? activity
    }

    static func stepDetail(_ name: String, _ input: JSONValue) -> String {
        for key in ["command", "file_path", "notebook_path", "pattern", "url", "query", "description", "prompt"] {
            if let v = input[key]?.stringValue { return String(v.prefix(300)) }
        }
        return ""
    }
}
