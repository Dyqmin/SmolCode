import Foundation
import Testing
@testable import ReadModel

/// The Task list (ADR 0104): built from the desktop app's `update_plan`, `TodoWrite`, and `TaskCreate` /
/// `TaskUpdate` (shapes: cli-facts, "Task lists").
struct TaskListTests {
    private func file(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tasks-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private func prompt(_ id: String, _ text: String, parent: String? = nil) -> String {
        let p = parent.map { #","parentUuid":"\#($0)""# } ?? ""
        return #"{"type":"user","uuid":"\#(id)"\#(p),"message":{"role":"user","content":"\#(text)"},"promptSource":"typed","origin":{"kind":"human"}}"#
    }

    private func call(_ uuid: String, _ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }

    private func result(_ uuid: String, _ id: String, _ text: String, error: Bool = false) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)","is_error":\#(error)}]}}"#
    }

    private func text(_ uuid: String, _ t: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"text","text":"\#(t)"}]}}"#
    }

    private func bash(_ uuid: String, _ id: String) -> String {
        call(uuid, id, "Bash", #"{"command":"ls"}"#)
    }

    private func outline(_ url: URL) throws -> TranscriptOutlineBuilder {
        var b = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: url).extendOutline(&b)
        return b
    }

    private func list(after call: TaskListCall, _ b: TranscriptOutlineBuilder, _ url: URL) -> TaskList {
        let calls = b.taskListCalls
        let end = calls.firstIndex(of: call)!
        return TaskLists.fold(Array(calls[...end]), reader: TranscriptFileReader(fileURL: url))
    }

    @Test func desktopPlanIsItsOwnRowAndAdvances() throws {
        let plan = "mcp__ccd_turn__update_plan"
        let url = try file([
            prompt("u1", "do it"),
            call("a1", "p1", plan, #"{"items":[{"content":"Check out master","status":"in_progress"},{"content":"Run the generator","status":"pending"},{"content":"Verify","status":"pending"}],"scope":"first_task"}"#),
            result("r1", "p1", "Plan shown (3 steps)."),
            bash("a2", "b1"), result("r2", "b1", "ok"),
            call("a3", "p2", plan, #"{"advance":true}"#),
            result("r3", "p2", "Plan updated: step 2 of 3 is in progress."),
            text("a4", "Which name?"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let b = try outline(url)
        let rows = b.rows
        // prompt, the list, the run, the list again (newest), the question.
        #expect(rows.count == 5)
        guard case .taskList(let first, false) = rows[1], case .toolRun(let steps, _) = rows[2],
              case .taskList(let second, true) = rows[3] else { Issue.record("rows: \(rows)"); return }
        #expect(steps.count == 1 && ToolRunSummary.text(for: steps) == "Ran a command")

        let before = list(after: first.last!, b, url)
        #expect(before.items.map(\.status) == [.inProgress, .pending, .pending])
        let after = list(after: second.last!, b, url)
        #expect(after.items.map(\.text) == ["Check out master", "Run the generator", "Verify"])
        #expect(after.items.map(\.status) == [.completed, .inProgress, .pending])
        #expect(after.completed == 1 && after.current?.text == "Run the generator")
    }

    @Test func taskToolsCreateUpdateAndDelete() throws {
        let url = try file([
            prompt("u1", "plan it"),
            call("a1", "c1", "TaskCreate", #"{"subject":"alpha","description":"alpha"}"#),
            result("r1", "c1", "Task #1 created successfully: alpha"),
            call("a2", "c2", "TaskCreate", #"{"subject":"beta","description":"beta"}"#),
            result("r2", "c2", "Task #2 created successfully: beta"),
            call("a3", "c3", "TaskCreate", #"{"subject":"gamma","description":"gamma"}"#),
            result("r3", "c3", "Task #3 created successfully: gamma"),
            call("a4", "c4", "TaskUpdate", #"{"taskId":"1","status":"completed"}"#),
            result("r4", "c4", "Updated task #1 status"),
            call("a5", "c5", "TaskUpdate", #"{"taskId":"3","status":"deleted"}"#),
            result("r5", "c5", "Updated task #3 deleted"),
            call("a6", "c6", "TaskUpdate", #"{"taskId":"2","status":"in_progress","subject":"beta, renamed"}"#),
            result("r6", "c6", "Updated task #2 status"),
            call("a7", "c7", "TaskUpdate", #"{"taskId":"1","status":"pending"}"#),
            result("r7", "c7", "Task not found", error: true),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let b = try outline(url)
        // Calls one after another share one row.
        #expect(b.rows.count == 2)
        guard case .taskList(let calls, true) = b.rows[1] else { Issue.record("rows: \(b.rows)"); return }
        #expect(calls.count == 7 && calls.allSatisfy { $0.resultOffset != nil } && calls[6].isError)
        let l = list(after: calls.last!, b, url)
        // The failed update changed nothing.
        #expect(l.items == [TaskListItem(id: "1", text: "alpha", status: .completed),
                            TaskListItem(id: "2", text: "beta, renamed", status: .inProgress)])
    }

    @Test func todoWriteReplacesTheList() throws {
        let url = try file([
            prompt("u1", "go"),
            call("a1", "t1", "TodoWrite", #"{"todos":[{"content":"a","status":"in_progress","activeForm":"Doing a"},{"content":"b","status":"pending","activeForm":"Doing b"}]}"#),
            result("r1", "t1", "ok"),
            text("a2", "Working."),
            call("a3", "t2", "TodoWrite", #"{"todos":[{"content":"a","status":"completed","activeForm":"Doing a"},{"content":"b","status":"completed","activeForm":"Doing b"}]}"#),
            result("r3", "t2", "ok"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let b = try outline(url)
        guard case .taskList(_, false) = b.rows[1], case .taskList(let calls, true) = b.rows[3] else { Issue.record("rows: \(b.rows)"); return }
        let l = list(after: calls[0], b, url)
        #expect(l.isDone && l.items.count == 2)
    }

    @Test func aRewindDropsTheOldBranchsTaskList() throws {
        let plan = "mcp__ccd_turn__update_plan"
        let url = try file([
            prompt("u1", "first"),
            call("a1", "p1", plan, #"{"items":[{"content":"one","status":"in_progress"}]}"#),
            result("r1", "p1", "Plan shown (1 steps)."),
            text("a2", "ok"),
            prompt("u2", "second"),
            call("a3", "p2", plan, #"{"items":[{"content":"two","status":"in_progress"}]}"#),
            result("r3", "p2", "Plan shown (1 steps)."),
            // Rewound to after the first reply: the second prompt's branch is gone.
            prompt("u3", "instead", parent: "a2"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let b = try outline(url)
        #expect(b.taskListCalls.count == 1)
        let lists = b.rows.filter { if case .taskList = $0 { true } else { false } }
        #expect(lists.count == 1)
        guard case .taskList(_, true)? = lists.first else { Issue.record("the remaining list should be the newest"); return }
    }

    @Test func advanceStartsTheFirstPendingStepWhenNoneIsInProgress() {
        var l = TaskList(items: [TaskListItem(text: "a", status: .completed), TaskListItem(text: "b", status: .pending)])
        TaskLists.apply(&l, name: TaskLists.updatePlan, input: ["advance": .bool(true)], result: nil)
        #expect(l.items.map(\.status) == [.completed, .inProgress])
        TaskLists.apply(&l, name: TaskLists.updatePlan, input: ["advance": .bool(true)], result: nil)
        #expect(l.isDone)
    }
}
