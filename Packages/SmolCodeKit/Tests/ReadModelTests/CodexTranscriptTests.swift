import AppCore
import Foundation
@testable import ReadModel
import Testing

/// Codex rollout lines (synthetic, in the shape codex-cli 0.180.0 writes) through the same outline as Claude Code's.
struct CodexTranscriptTests {
    static func line(_ type: String, _ payload: String) -> String {
        #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"\#(type)","payload":\#(payload)}"#
    }
    static func item(_ json: String) -> String {
        line("event_msg", #"{"type":"item_completed","thread_id":"t","turn_id":"u","item":\#(json)}"#)
    }
    static func command(_ id: String, _ script: String, parsed: String, status: String = "completed", output: String = "") -> String {
        item(#"{"type":"CommandExecution","id":"\#(id)","command":["/bin/zsh","-lc","\#(script)"],"parsed_cmd":\#(parsed),"status":"\#(status)","aggregated_output":"\#(output)","exit_code":0}"#)
    }
    static let prompt = item(#"{"type":"UserMessage","id":"p1","content":[{"type":"text","text":"Add a line"}]}"#)
    static let reply = item(#"{"type":"AgentMessage","id":"m1","content":[{"type":"Text","text":"Done."}],"phase":"final_answer"}"#)
    static let patch = item(#"{"type":"FileChange","id":"f1","status":"completed","stdout":"Success","stderr":"","changes":{"/r/b.txt":{"type":"update","unified_diff":"@@ -1,3 +1,3 @@\n alpha\n-beta\n+BETA\n gamma\n","move_path":null},"/r/a.py":{"type":"add","content":"print(1)\n"}}}"#)

    func reader(_ lines: [String]) throws -> TranscriptFileReader {
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "rollout-2026-12-26T10-00-00-t.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return TranscriptFileReader(fileURL: url)
    }

    func rows(_ reader: TranscriptFileReader) throws -> [TranscriptRow] {
        var b = TranscriptOutlineBuilder(includeUnsupported: true)
        try reader.extendOutline(&b)
        return b.rows
    }

    @Test func aTurnBecomesPromptStepsAndReply() throws {
        let r = try reader([
            Self.line("session_meta", #"{"id":"t","cwd":"/r"}"#),
            Self.line("response_item", #"{"type":"message","role":"developer"}"#),
            Self.prompt,
            Self.command("c1", "cat a.txt", parsed: #"[{"type":"read","cmd":"cat a.txt","name":"a.txt","path":"a.txt"}]"#),
            Self.command("c2", "wc -l a.txt", parsed: #"[{"type":"unknown","cmd":"wc -l a.txt"}]"#, output: "3 a.txt"),
            Self.reply,
        ])
        let rows = try rows(r)
        #expect(rows.count == 3)
        guard case .prompt = rows[0], case .toolRun(let steps, _) = rows[1], case .assistantMessage(let id, _) = rows[2] else {
            Issue.record("unexpected rows \(rows)"); return
        }
        #expect(id == "m1")
        #expect(steps.map(\.toolKind) == [.read, .execute])
        #expect(steps.allSatisfy { $0.resultOffset == $0.callOffset })
        #expect(ToolRunSummary.text(for: steps) == "Read a file, ran a command")
    }

    @Test func aPromptsImagesAreCountedAndRead() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString).png")
        try Data([9]).write(to: file)
        let r = try reader([Self.item(#"{"type":"UserMessage","id":"p","content":[{"type":"image","image_url":"data:image/png;base64,AQID"},{"type":"local_image","path":"\#(file.path)"},{"type":"text","text":"Look"}]}"#)])
        let m = try #require(try r.readMetadata().items.first)
        #expect(m.imageCount == 2 && m.promptText == "Look" && m.isRealPrompt)
        #expect(PromptImages.read(r, at: m.offset).map(\.data) == [Data([1, 2, 3]), Data([9])])
        try FileManager.default.removeItem(at: file)
        #expect(PromptImages.read(r, at: m.offset).count == 1)
    }

    /// The call and its result are one line: each side is read on its own.
    @Test func oneLineHoldsTheCallAndItsResult() throws {
        let r = try reader([Self.command("c", "wc -l a.txt", parsed: "[]", status: "failed", output: "denied")])
        guard case .toolRun(let steps, _) = try rows(r)[0], case .assistant(_, let blocks)? = try r.entry(at: steps[0].callOffset),
              case .toolResults(_, let results)? = try r.resultEntry(at: steps[0].resultOffset!) else { Issue.record("no call or result"); return }
        #expect(blocks == [.toolUse(id: "c", name: "Shell", input: ["command": "wc -l a.txt"])])
        #expect(results == [ToolResult(toolUseID: "c", text: "denied", isError: true)])
        #expect(steps[0].isError)
    }

    /// Stopped by the user, or refused: neither is a failure.
    @Test func stoppedAndRefusedCommandsAreNotFailures() throws {
        func stop(_ status: String, exit: Int) throws -> Interruption.ToolStop? {
            let r = try reader([Self.item(#"{"type":"CommandExecution","id":"c","command":["sh","-lc","x"],"status":"\#(status)","exit_code":\#(exit)}"#)])
            guard case .toolResults(_, let results)? = try r.resultEntry(at: 0) else { return nil }
            return Interruption.toolStop(results[0].text)
        }
        #expect(try stop("failed", exit: -1) == .stopped)
        #expect(try stop("declined", exit: 0) == .declined(note: nil))
        #expect(try stop("failed", exit: 1) == nil)
    }

    /// `gh pr create` is how a Codex Session's own PR is known (ADR 0217).
    @Test func aCreatedPullRequestIsRead() throws {
        func pr(_ script: String, _ output: String, status: String = "completed") throws -> String? {
            try reader([Self.command("c", script, parsed: "[]", status: status, output: output)]).readMetadata().items.compactMap(\.pullRequest?.url).first
        }
        let url = "https://github.com/acme/webapp/pull/12"
        let pushed = #"remote: https://github.com/acme/webapp/pull/new/x\n"#
        #expect(try pr("git push -u origin x && gh pr create --fill", pushed + url + #"\n"#) == url)
        #expect(try pr("gh -R acme/webapp pr create --fill", url) == url)
        #expect(try pr("gh pr create --fill", url, status: "failed") == nil)
        #expect(try pr("gh pr view 12", url) == nil)
        #expect(try pr("gh pr create --dry-run", "Would have created " + url) == nil)
    }

    /// The live item and its line spell the same things differently, and must read the same.
    @Test func liveAndWrittenItemsReadTheSame() throws {
        func calls(_ json: String) throws -> [CodexItem.Call] { CodexItem.calls(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }
        #expect(try calls(#"{"type":"commandExecution","command":"/bin/zsh -lc \"printf '%s\\\\n' a\"","commandActions":[]}"#)
                == calls(#"{"type":"CommandExecution","command":["/bin/zsh","-lc","printf '%s\\n' a"],"parsed_cmd":[]}"#))
        #expect(try calls(#"{"type":"fileChange","changes":[{"path":"/a","kind":{"type":"update","move_path":null},"diff":"@@ -1 +1 @@\n-x\n+y\n"}]}"#)
                == calls(#"{"type":"FileChange","changes":{"/a":{"type":"update","unified_diff":"@@ -1 +1 @@\n-x\n+y\n","move_path":null}}}"#))
    }

    @Test func aPatchReadsAsOneChangePerFile() throws {
        let changes = try FileChanges.read(try reader([Self.patch]))
        #expect(changes.map(\.path) == ["/r/a.py", "/r/b.txt"])
        #expect(changes.map(\.added) == [1, 1])
        #expect(changes.map(\.removed) == [0, 1])
    }

    @Test func aStoppedTurnAndAnUnknownItemShow() throws {
        let rows = try rows(try reader([
            Self.item(#"{"type":"SomethingNew","id":"x"}"#),
            Self.line("event_msg", #"{"type":"turn_aborted","reason":"interrupted"}"#),
        ]))
        guard case .toolRun(let steps, _) = rows[0], case .stopped = rows[1] else { Issue.record("unexpected rows \(rows)"); return }
        #expect(steps[0].name == "SomethingNew")
    }

    static func wrapUp(_ id: String, success: Bool) -> String {
        item(#"{"type":"DynamicToolCall","id":"\#(id)","namespace":"\#(AppToolNames.server("turn"))","tool":"wrap_up","arguments":{"recap":"Fixed.","ask":"Commit?","answers":["Yes"],"blocked":true},"status":"\#(success ? "completed" : "failed")","content_items":[{"type":"inputText","text":"Shown"}],"success":\#(success)}"#)
    }

    /// The app's `wrap_up` (ADR 0215) is the Next step row, as with Claude Code; a refused one leaves no status.
    @Test func theAppsWrapUpIsANextStep() throws {
        let r = try reader([Self.prompt, Self.wrapUp("w", success: true), Self.reply])
        let rows = try rows(r)
        guard rows.count == 3, case .nextStep(let step) = rows[1] else { Issue.record("unexpected rows \(rows)"); return }
        #expect(step.resultOffset != nil && !step.isError)
        for success in [true, false] {
            let line = Data(Self.wrapUp("w", success: success).utf8)
            let item = try JSONDecoder().decode(JSONValue.self, from: line)["payload"]?["item"] ?? .null
            #expect(CodexItem.calls(item).map(\.name) == [AppToolNames.wrapUp])
        }
    }

    /// What the app tells the agent about nested Sessions (ADR 0216) isn't the user's text, and a note isn't a prompt.
    @Test func theAppsOwnWordsAreNotThePrompt() throws {
        func prompt(_ id: String, _ text: String) throws -> String {
            Self.item(#"{"type":"UserMessage","id":"\#(id)","content":[{"type":"text","text":\#(String(decoding: try JSONEncoder().encode(text), as: UTF8.self))}]}"#)
        }
        let r = try reader([try prompt("a", NestedSessions.reminder("Dismissed.") + "What's left?"), Self.reply,
                            try prompt("b", NestedSessions.note(summary: "Message", body: "Done."))])
        var metadata: [EntryMetadata] = []
        try r.forEachMetadata { metadata.append($0) }
        #expect(metadata.filter(\.isRealPrompt).map(\.promptText) == ["What's left?"])
        #expect(metadata.last?.isCLIEvent == true)
    }

    @Test func anUnknownLineIsUnsupportedNotAnError() throws {
        guard case .unsupported(_, let type)? = try rows(try reader([Self.line("new_kind", "{}")])).first else {
            Issue.record("expected an unsupported row"); return
        }
        #expect(type == "new_kind")
    }

    @Test func theFileNameSaysTheFormat() {
        #expect(TranscriptFormat.of(URL(fileURLWithPath: "/x/rollout-2026-12-26T10-00-00-t.jsonl")) == .codex)
        #expect(TranscriptFormat.of(URL(fileURLWithPath: "/x/0b3f.jsonl")) == .claudeCode)
    }

    private static let thread = "01a2b2ff-0000-7000-8000-000000000001"
    static func count(input: Int, total: Int, window: Int = 258_400) -> String {
        line("event_msg", #"{"type":"token_count","info":{"total_token_usage":{"input_tokens":900000,"total_tokens":900000},"last_token_usage":{"input_tokens":\#(input),"output_tokens":5,"total_tokens":\#(total)},"model_context_window":\#(window)}}"#)
    }

    @Test func aCountSaysWhatFillsTheContext() throws {
        let read = try reader([Self.count(input: 12_456, total: 12_461), Self.line("event_msg", #"{"type":"token_count","info":null}"#),
                               Self.count(input: 0, total: 14_872, window: 475_000)]).readMetadata()
        #expect(read.items.map(\.contextFill) == [ContextFill(tokens: 12_461, window: 258_400), nil, ContextFill(tokens: 14_872, window: 475_000)])
        #expect(read.unsupported.isEmpty)
    }

    /// Codex counts again, its estimate of what's left, before the line that marks the compaction.
    @Test func aCompactionKnowsTheTokensBeforeIt() throws {
        func compaction(_ id: String, left: Int) -> [String] {
            [Self.line("compacted", #"{"message":""}"#), Self.line("turn_context", "{}"), Self.count(input: 0, total: left),
             Self.item(#"{"type":"ContextCompaction","id":"\#(id)"}"#)]
        }
        let lines = [Self.prompt, Self.count(input: 240_000, total: 246_000)] + compaction("c1", left: 14_872)
            + [Self.count(input: 12_518, total: 12_523)] + compaction("c2", left: 9_000)
        let before = try rows(reader(lines)).compactMap { row -> Int? in
            if case .compaction(_, _, let tokens) = row { tokens } else { nil }
        }
        #expect(before == [246_000, 12_523])
    }

    private static func event(_ thread: String, _ turn: String, _ item: String) -> String {
        line("event_msg", #"{"type":"item_completed","thread_id":"\#(thread)","turn_id":"\#(turn)","item":\#(item)}"#)
    }

    /// A review as Codex writes it: the reviewer's lines are in the same file, under a thread and a turn of its own.
    private func review() throws -> TranscriptFileReader {
        let own = Self.thread, other = "01a2b2ff-0000-7000-8000-000000000002"
        let lines = [
            Self.line("session_meta", #"{"id":"\#(own)","cwd":"/r"}"#),
            Self.event(own, "R", #"{"type":"EnteredReviewMode","id":"e","target":{"type":"custom","instructions":"only a.txt"}}"#),
            Self.line("event_msg", #"{"type":"task_started","turn_id":"inner"}"#),
            Self.event(other, "inner", #"{"type":"UserMessage","id":"hidden","content":[{"type":"text","text":"Review this."}]}"#),
            Self.event(other, "inner", #"{"type":"CommandExecution","id":"c","command":["/bin/zsh","-lc","ls"],"parsed_cmd":[],"status":"completed","aggregated_output":"","exit_code":0}"#),
            Self.event(own, "R", #"{"type":"ExitedReviewMode","id":"x","review_output":{"findings":[]}}"#),
            Self.event(own, "R", #"{"type":"AgentMessage","id":"m","content":[{"type":"Text","text":"Fine."}]}"#),
            Self.line("event_msg", #"{"type":"task_complete","turn_id":"R"}"#),
            Self.event(own, "next", #"{"type":"UserMessage","id":"p","content":[{"type":"text","text":"Thanks"}]}"#),
        ]
        let dir = FileManager.default.temporaryDirectory.appending(path: "codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "rollout-2026-12-26T10-00-00-\(own).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return TranscriptFileReader(fileURL: url)
    }

    @Test func aReviewShowsAsItsCommandAndTheReviewersPromptDoesNot() throws {
        let reader = try review()
        #expect(try reader.readMetadata().items.filter(\.isRealPrompt).map(\.promptText) == ["/review only a.txt", "Thanks"])
        let rows = try rows(reader)
        guard rows.count == 4, case .prompt = rows[0], case .toolRun = rows[1], case .assistantMessage("m", _) = rows[2], case .prompt = rows[3] else {
            Issue.record("unexpected rows \(rows)"); return
        }
    }

    /// As it's typed, so it can be sent again.
    @Test(arguments: [(#"{"type":"baseBranch","branch":"origin/main"}"#, "/review against origin/main"), (#"{"type":"commit","sha":"HEAD~1","title":null}"#, "/review commit HEAD~1"),
                      (#"{"type":"commit","sha":"03201aa0d295aea26aca869aa23874f8f580ff78"}"#, "/review commit 03201aa0d2"), (#"{"type":"uncommittedChanges"}"#, "/review")])
    func aReviewsTargetReadsAsItsCommand(target: String, command: String) throws {
        let r = try reader([Self.item(#"{"type":"EnteredReviewMode","id":"e","target":\#(target)}"#)])
        #expect(try r.readMetadata().items.map(\.promptText) == [command])
    }

    @Test func aReviewIsOneTurn() throws {
        let turns = try review().codexTurns()
        #expect(turns.turns.map(\.id) == ["R", "next"] && turns.turns.map(\.isReview) == [true, false])
        #expect(turns.turns[0].hasEnded && turns.turns[0].lastLine == "m")
        #expect(turns.turn(ofLine: "c")?.turn.id == "R" && turns.turn(ofLine: "c")?.isSplit == false && turns.turn(begunBy: "e")?.id == "R")
        #expect(turns.turn(begunBy: "p")?.isReview == false)
    }

    /// A goal's turns have no prompt: the command stands for it, once, and a line for each turn after the first (ADR 0226).
    @Test func aGoalIsOnePromptAndALinePerTurn() throws {
        func goal(_ status: String, at time: Int = 1) -> String {
            Self.line("event_msg", #"{"type":"thread_goal_updated","goal":{"objective":"Say \"hi\"","status":"\#(status)","createdAt":\#(time)}}"#)
        }
        let turn = Self.line("event_msg", #"{"type":"task_started","turn_id":"u","turn_attribution":{"turn_trigger":"goal"}}"#)
        let own = Self.line("event_msg", #"{"type":"task_started","turn_id":"v","turn_attribution":{}}"#)
        let r = try reader([Self.line("session_meta", #"{"id":"t","cwd":"/r"}"#), goal("active"), turn, Self.reply, turn, Self.reply, goal("paused"),
                            own, Self.prompt, Self.reply, goal("active"), turn, Self.reply, goal("active", at: 2), turn, Self.reply])
        let rows = try rows(r)
        let kinds = rows.map { row -> String in
            switch row {
            case .prompt: "prompt"
            case .assistantMessage: "reply"
            case .goalTurn(_, .turn): "turn"
            case .goalTurn(_, .resumed): "resumed"
            default: "\(row)"
            }
        }
        #expect(kinds == ["prompt", "reply", "turn", "reply", "prompt", "reply", "resumed", "reply", "prompt", "reply"])
        #expect(try r.readMetadata().items.first(where: \.isRealPrompt)?.promptText == #"/goal Say "hi""#)
    }
}
