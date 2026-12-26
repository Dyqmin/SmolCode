import AppCore
import Foundation
import TestFixtures
import Testing
@testable import ReadModel

private let manifest = Fixtures.manifest
private func url(_ scenario: String, _ cwd: String) -> URL {
    Fixtures.transcript(cwd: manifest.cwds[cwd]!, session: manifest.sessions[scenario]!)
}

private func outline(_ u: URL, unsupported: Bool = false, splitErrors: Bool = false) throws -> [TranscriptRow] {
    var b = TranscriptOutlineBuilder(includeUnsupported: unsupported, splitErrors: splitErrors)
    try TranscriptFileReader(fileURL: u).extendOutline(&b)
    return b.rows
}

struct TranscriptOutlineTests {
    @Test func splitAssistantMessageIsOneRow() throws {
        let rows = try outline(url("basic", "repoA"))
        let messages = rows.compactMap { r -> [ByteOffset]? in
            if case .assistantMessage(_, let offsets) = r { return offsets }
            return nil
        }
        // The fixture's split message is a thinking line plus a text line; the text stays one prose row. Its
        // thinking has no text (the CLI's default, cli-facts.md), so it gets no step, like the desktop app.
        #expect(!messages.isEmpty)
        let thinkingSteps = rows.flatMap { r -> [ToolStep] in if case .toolRun(let s, _) = r { s } else { [] } }
            .filter { if case .thinking = $0.kind { true } else { false } }
        #expect(thinkingSteps.isEmpty)
        guard case .prompt = rows.first else { Issue.record("first row should be the prompt"); return }
        // Every message.id appears in exactly one row.
        let ids = rows.compactMap { r -> String? in if case .assistantMessage(let id, _) = r { id } else { nil } }
        #expect(Set(ids).count == ids.count)
    }

    @Test func toolRunsCollapseAndResultsAttach() throws {
        let rows = try outline(url("basic", "repoA"))
        let runs = rows.compactMap { r -> [ToolStep]? in if case .toolRun(let s, _) = r { s } else { nil } }
        #expect(!runs.isEmpty)
        #expect(runs.flatMap { $0 }.allSatisfy { $0.resultOffset != nil })
    }

    @Test func failingStepsStayInTheirGroupLikeTheDesktopApp() throws {
        let rows = try outline(url("errors", "repoB"))
        let runs = rows.compactMap { r -> (steps: [ToolStep], hasError: Bool)? in
            if case .toolRun(let s, let e) = r { (s, e) } else { nil }
        }
        #expect(runs.allSatisfy { !$0.hasError })
        #expect(runs.contains { $0.steps.count > 1 && $0.steps.contains(where: \.isError) })
    }

    @Test func debugSplitPutsEachFailureInItsOwnExpandedGroup() throws {
        let rows = try outline(url("errors", "repoB"), splitErrors: true)
        let failing = rows.compactMap { r -> [ToolStep]? in if case .toolRun(let s, true) = r { s } else { nil } }
        #expect(!failing.isEmpty)
        #expect(failing.allSatisfy { $0.count == 1 && $0[0].isError })
    }

    @Test func compactionMarkerAndCollapsedSummary() throws {
        let rows = try outline(url("compaction", "repoA"))
        let compactionIndex = try #require(rows.firstIndex { if case .compaction = $0 { true } else { false } })
        if case .compaction(_, _, let before) = rows[compactionIndex] { #expect(before == 216_474) }
        guard case .compactSummary = rows[compactionIndex + 1] else { Issue.record("summary must follow the marker"); return }
    }

    @Test func unsupportedRowsOnlyInDebug() throws {
        let u = url("unknown", "other")
        #expect(!(try outline(u)).contains { if case .unsupported = $0 { true } else { false } })
        #expect(try outline(u, unsupported: true).contains { if case .unsupported = $0 { true } else { false } })
    }

    @Test func incrementalEqualsWhole() throws {
        for (scenario, cwd) in [("basic", "repoA"), ("errors", "repoB"), ("compaction", "repoA"), ("mixed", "repoB")] {
            let u = url(scenario, cwd)
            let whole = try outline(u)
            let size = UInt64(try Data(contentsOf: u).count)
            for cut in stride(from: UInt64(0), to: size, by: 997) {
                var b = TranscriptOutlineBuilder()
                let reader = TranscriptFileReader(fileURL: u)
                b.readOffset = try reader.forEachMetadata(from: 0, upTo: cut, { b.append($0) })
                try reader.extendOutline(&b)
                #expect(b.rows == whole, "\(scenario) cut at \(cut)")
            }
        }
    }

    @Test func summaryText() {
        func step(_ n: String, done: Bool = true, error: Bool = false) -> ToolStep {
            ToolStep(name: n, toolUseID: nil, callOffset: 0, resultOffset: done ? 1 : nil, isError: error)
        }
        #expect(ToolRunSummary.text(for: [step("Read"), step("Read"), step("Edit"), step("Bash")]) == "Read 2 files, edited a file, ran a command")
        #expect(ToolRunSummary.text(for: [step("Bash", error: true)]) == "Ran a command")
        #expect(ToolRunSummary.text(for: [step("Bash", error: true)], markFailures: true) == "Ran a command ✗")
        #expect(ToolRunSummary.text(for: [step("Grep", done: false)]) == "Searched the code …")
        // The desktop app's own turn tools are left out; MCP tools read as "tool (server)".
        #expect(ToolRunSummary.text(for: [step("mcp__ccd_turn__update_plan"), step("Skill"), step("Bash")]) == "Ran a skill, ran a command")
        #expect(ToolRunSummary.text(for: [step("mcp__github__create_issue")]) == "Used create_issue (github)")
        #expect(ToolRunSummary.text(for: [step(AppToolNames.messageSession)]) == "Sent a message to a nested Session")
        #expect(ToolRunSummary.text(for: [step("mcp__ccd_turn__wrap_up")]) == "Updated the plan")
    }

    @Test func narrationUnderUpdatesIsProse() throws {
        // ADR 0147: thinking with text under `thinkingDisplay: "updates"` is narration, shown as text; empty
        // thinking still gets nothing.
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"},"promptSource":"typed","origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"a1","thinkingDisplay":"updates","message":{"id":"m1","role":"assistant","content":[{"type":"thinking","thinking":"","signature":"s"}]}}"#,
            #"{"type":"assistant","uuid":"a2","thinkingDisplay":"updates","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","uuid":"a3","thinkingDisplay":"updates","message":{"id":"m2","role":"assistant","content":[{"type":"thinking","thinking":"Checking the branch next.\n\n","signature":"s"}]}}"#,
            #"{"type":"assistant","uuid":"a4","thinkingDisplay":"updates","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"git status"}}]}}"#,
            #"{"type":"user","uuid":"r2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]}}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "narration-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try outline(file)
        let kinds = rows.map { r -> String in
            switch r {
            case .prompt: "prompt"
            case .assistantMessage: "prose"
            case .toolRun(let steps, _): "run\(steps.count)"
            default: "other"
            }
        }
        #expect(kinds == ["prompt", "run1", "prose", "run1"])
        guard case .assistantMessage(_, let offsets) = rows[2],
              case .assistant(_, let blocks)? = try TranscriptFileReader(fileURL: file).entry(at: offsets[0]) else {
            Issue.record("no prose row"); return
        }
        #expect(blocks == [.text("Checking the branch next.\n\n")])
    }

    @Test func thinkingAndCLIEventsJoinTheRunAndAreNeverPrompts() throws {
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"ok do it"},"promptSource":"typed","origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"thinking","thinking":"plan","signature":"s"}]}}"#,
            #"{"type":"assistant","uuid":"a2","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","uuid":"a3","message":{"id":"m2","role":"assistant","content":[{"type":"thinking","thinking":"next","signature":"s"}]}}"#,
            #"{"type":"assistant","uuid":"a4","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"mcp__ccd_turn__wrap_up","input":{}}]}}"#,
            #"{"type":"user","uuid":"r2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]}}"#,
            #"{"type":"assistant","uuid":"a5","message":{"id":"m3","role":"assistant","content":[{"type":"text","text":"Started it in the background."}]}}"#,
            #"{"type":"user","uuid":"n1","message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n<summary>Background command \"Validate\" completed (exit code 0)</summary>\n</task-notification>"},"promptSource":"system","origin":{"kind":"task-notification"}}"#,
            #"{"type":"user","uuid":"n2","isMeta":true,"message":{"role":"user","content":"[Subagent hand-back] report"},"promptSource":"system","origin":{"kind":"peer"}}"#,
            #"{"type":"assistant","uuid":"a6","message":{"id":"m4","role":"assistant","content":[{"type":"text","text":"Done."}]}}"#,
            #"{"type":"user","uuid":"n3","message":{"role":"user","content":"<task-notification>\n<status>failed</status>\n<summary>Background command \"Rerun\" failed with exit code 144</summary>\n</task-notification>"},"promptSource":"system","origin":{"kind":"task-notification"}}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "events-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try outline(file)

        // prompt, one run (thinking, Bash, thinking), wrap_up's own row (ADR 0143), prose, one run (two events),
        // prose, failed event.
        let kinds = rows.map { r -> String in
            switch r {
            case .prompt: "prompt"
            case .assistantMessage: "prose"
            case .toolRun(let steps, let err): "run\(steps.count)\(err ? "!" : "")"
            case .nextStep: "next"
            default: "other"
            }
        }
        #expect(kinds == ["prompt", "run3", "next", "prose", "run2", "prose", "run1"])  // a failed event stays unmarked (ADR 0043)
        guard case .toolRun(let first, _) = rows[1], case .toolRun(let events, _) = rows[4] else { return }
        #expect(ToolRunSummary.text(for: first) == "Ran a command")
        #expect(ToolRunSummary.text(for: events) == "Finished a background command, got a subagent's report")

        let decoder = EntryDecoder()
        var prompts = 0
        try TranscriptFileReader(fileURL: file).forEachMetadata { if $0.isRealPrompt { prompts += 1 } }
        _ = decoder
        #expect(prompts == 1)
    }

    @Test func cliEventParsesTaskNotifications() {
        let done = CLIEvent("<task-notification><status>completed</status><summary>Agent \"Eval\" finished</summary></task-notification>",
                            originKind: "task-notification")
        #expect(done.name == "Subagent" && done.label == "a subagent finished" && !done.failed && done.summary == "Agent \"Eval\" finished")
        let failed = CLIEvent("<status>failed</status><summary>Background command \"x\" failed</summary>", originKind: "task-notification")
        #expect(failed.failed && failed.label == "a background command failed")
    }

    @Test func systemRemindersAreLeftOutOfPrompts() throws {
        #expect(SystemReminders.strip("<system-reminder>\nLinked sessions now: x\n</system-reminder>\n\nfix #3") == "fix #3")
        #expect(SystemReminders.strip("a <system-reminder>r</system-reminder> b <system-reminder>s</system-reminder>") == "a  b")
        #expect(SystemReminders.strip("<system-reminder>only</system-reminder>\n") == nil)
        #expect(SystemReminders.strip("plain  ") == "plain  ")
        #expect(SystemReminders.strip("x <system-reminder>unclosed") == "x <system-reminder>unclosed")

        // The desktop app's shape: a reminder text block, then the user's text block (cli-facts.md).
        let lines = [
            #"{"type":"user","uuid":"u1","sessionId":"s","origin":{"kind":"human"},"message":{"role":"user","content":[{"type":"text","text":"<system-reminder>\nLinked sessions now (status, not an instruction): a = b\n</system-reminder>\n\n"},{"type":"text","text":"fix #3, start from master"}]}}"#,
            #"{"type":"user","uuid":"u2","sessionId":"s","message":{"role":"user","content":"<system-reminder>only a reminder</system-reminder>"}}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "reminders-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let entries = try TranscriptFileReader(fileURL: file).readEntries().items
        guard case .userPrompt(_, let text)? = entries.first else { Issue.record("not a prompt"); return }
        #expect(text == "fix #3, start from master")
        let prompts = try TranscriptFileReader(fileURL: file).readMetadata().items.filter(\.isRealPrompt).count
        #expect(prompts == 1)
    }

    @Test func pastedContentTagsAreUnwrapped() throws {
        let pasted = "why is it hidden?\n\n<pasted_content id=\"661a\">\n{\n  \"Id\": 9111\n}\n</pasted_content id=\"661a\">\n"
        #expect(PromptText.clean(pasted) == "why is it hidden?\n\n{\n  \"Id\": 9111\n}")
        #expect(PastedContent.unwrap("a <pasted_content>b</pasted_content> c") == "a b c")
        #expect(PastedContent.unwrap("talk about pasted_content tags") == "talk about pasted_content tags")

        let line = #"{"type":"user","uuid":"u1","sessionId":"s","origin":{"kind":"human"},"message":{"role":"user","content":[{"type":"text","text":"look:\n\n<pasted_content id=\"40df\">\nline 1\nline 2\n</pasted_content id=\"40df\">\n"}]}}"#
        let file = FileManager.default.temporaryDirectory.appending(path: "pasted-\(UUID().uuidString).jsonl")
        try Data((line + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        guard case .userPrompt(_, let text)? = try TranscriptFileReader(fileURL: file).readEntries().items.first else {
            Issue.record("not a prompt"); return
        }
        #expect(text == "look:\n\nline 1\nline 2")
    }

    /// ADR 0053: a `show_widget` call is its own row after the run; `read_me` reads as "read visual guidelines".
    @Test func visualizeWidgetsGetTheirOwnRow() throws {
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"draw it"},"origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"mcp__visualize__read_me","input":{"modules":["diagram"]}}]}}"#,
            #"{"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"guide"}]}}"#,
            #"{"type":"assistant","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"mcp__visualize__show_widget","input":{"title":"flow","widget_code":"<svg viewBox=\"0 0 680 340\"></svg>"}}]}}"#,
            #"{"type":"user","uuid":"r2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"shown"}]}}"#,
            #"{"type":"assistant","uuid":"a3","message":{"id":"m3","role":"assistant","content":[{"type":"text","text":"Here it is."}]}}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "visual-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try outline(file)
        #expect(rows.count == 4)
        guard case .toolRun(let steps, _) = rows[1], case .visual(_, let id) = rows[2], case .assistantMessage = rows[3] else {
            Issue.record("expected prompt, run, visual, reply: \(rows)"); return
        }
        #expect(id == "t2")
        #expect(ToolRunSummary.text(for: steps) == "Read visual guidelines")
    }

    /// A refused `wrap_up` is its own row (ADR 0143, it draws no card): it never marks the group as failed.
    @Test func failingDesktopTurnToolsStayOutOfTheirGroup() throws {
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"commit it"},"promptSource":"typed","origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git commit"}}]}}"#,
            #"{"type":"user","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"mcp__ccd_turn__wrap_up","input":{}}]}}"#,
            #"{"type":"user","uuid":"r2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"Not shown: commit does not hold","is_error":true}]}}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "ccd-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try outline(file)
        #expect(rows.count == 3)
        guard case .toolRun(let steps, let hasError) = rows[1], case .nextStep(let wrapUp) = rows[2] else {
            Issue.record("rows: \(rows)"); return
        }
        #expect(!hasError && steps.count == 1 && wrapUp.isError)
        #expect(ToolRunSummary.text(for: steps) == "Ran a command")
    }
}

/// Rewinds and edits (ADR 0059): the CLI appends the new branch and leaves the old one in the file.
struct BranchOutlineTests {
    private func line(_ type: String, _ uuid: String, parent: String?, _ body: String) -> String {
        let p = parent.map { "\"\($0)\"" } ?? "null"
        let message = type == "user"
            ? "{\"role\":\"user\",\"content\":\"\(body)\"}"
            : "{\"id\":\"msg_\(uuid)\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"\(body)\"}]}"
        return "{\"parentUuid\":\(p),\"isSidechain\":false,\"type\":\"\(type)\",\"uuid\":\"\(uuid)\",\"timestamp\":\"2026-11-28T09:00:00.000Z\",\"sessionId\":\"s\",\"message\":\(message)}"
    }

    private func write(_ lines: [String]) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "branch-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    private func texts(_ rows: [TranscriptRow], _ u: URL) -> [String] {
        let reader = TranscriptFileReader(fileURL: u)
        return rows.compactMap { r in
            guard let o = r.offsets.last, let e = try? reader.entry(at: o) else { return nil }
            switch e {
            case .userPrompt(_, let t): return t
            case .assistant(_, let blocks): return blocks.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
            default: return nil
            }
        }
    }

    @Test func aPromptThatBranchesHidesTheOldBranch() throws {
        let u = try write([
            line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
            line("user", "u2", parent: "a1", "two"), line("assistant", "a2", parent: "u2", "TWO"),
            line("user", "u3", parent: "a1", "three"), line("assistant", "a3", parent: "u3", "THREE"),
        ])
        #expect(texts(try outline(u), u) == ["one", "ONE", "three", "THREE"])
    }

    @Test func theBranchIsFoundWhenTheFileGrowsIncrementally() throws {
        let first = [line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
                     line("user", "u2", parent: "a1", "two"), line("assistant", "a2", parent: "u2", "TWO")]
        let u = try write(first)
        var b = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: u).extendOutline(&b)
        #expect(b.rows.count == 4)
        let handle = try FileHandle(forWritingTo: u)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("user", "u3", parent: "u1", "edited") + "\n").utf8))
        try handle.close()
        try TranscriptFileReader(fileURL: u).extendOutline(&b)
        // Branching off the first prompt keeps only that prompt (an edit of the second prompt's reply's parent).
        #expect(texts(b.rows, u) == ["one", "edited"])
    }

    @Test func aLinearTranscriptIsUnchanged() throws {
        let u = try write([line("user", "u1", parent: nil, "one"), line("assistant", "a1", parent: "u1", "ONE"),
                           line("user", "u2", parent: "a1", "two")])
        #expect(texts(try outline(u), u) == ["one", "ONE", "two"])
    }
}

/// Claude Code's lines about a goal: the command, a line per verdict, and nothing of how the app pauses it (ADR 0226).
@Test func aClaudeGoalIsOnePromptAndItsVerdicts() throws {
    func user(_ text: String, meta: Bool = false) -> String {
        let content = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        return #"{"type":"user","uuid":"\#(UUID().uuidString)","isMeta":\#(meta),"message":{"role":"user","content":\#(content)}}"#
    }
    func command(_ args: String) -> String { user("<command-name>/goal</command-name>\n<command-message>goal</command-message>\n<command-args>\(args)</command-args>") }
    let reply = { (id: String) in #"{"type":"assistant","uuid":"\#(id)","message":{"id":"\#(id)","role":"assistant","content":[{"type":"text","text":"ok"}]}}"# }
    let lines = [command("G"), user("<local-command-stdout>Goal set: G</local-command-stdout>"), reply("a"),
                 user("Stop hook feedback:\n[G]: two tests fail", meta: true), reply("b"), user("Stop hook feedback:\n[lint.sh]: no", meta: true),
                 command("clear"), user("<local-command-stdout>Goal cleared: G</local-command-stdout>"), user("Why?"), reply("c"), command("G"), reply("d")]
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jsonl")
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var b = TranscriptOutlineBuilder()
    try TranscriptFileReader(fileURL: url).extendOutline(&b)
    let kinds = b.rows.map { row -> String in
        switch row {
        case .prompt: "prompt"
        case .assistantMessage: "reply"
        case .goalTurn(_, .note(let start)): String("Stop hook feedback:\n[G]: two tests fail".dropFirst(start))
        case .goalTurn(_, .resumed): "resumed"
        default: "\(row)"
        }
    }
    #expect(kinds == ["prompt", "reply", "two tests fail", "reply", "prompt", "reply", "resumed", "reply"])
}

@Test func theLastGoalStatusSaysWhetherItWasMet() {
    func line(_ met: Bool) -> String { #"{"type":"attachment","attachment":{"type":"goal_status","met":\#(met),"condition":"G"}}"# }
    func last(_ lines: [String]) -> Bool? { GoalStatus.lastMet(in: Data(lines.joined(separator: "\n").utf8)) }
    #expect(last([line(false), line(true), #"{"type":"user"}"#]) == true)
    #expect(last([line(true), line(false)]) == false && last([#"{"type":"user"}"#]) == nil)
}
