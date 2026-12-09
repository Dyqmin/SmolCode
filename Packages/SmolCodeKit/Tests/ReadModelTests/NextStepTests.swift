import AppCore
import Foundation
import Testing
@testable import ReadModel

/// The next step card (ADR 0143), from the desktop app's `wrap_up` (shapes: cli-facts, "Desktop app tool surface").
struct NextStepTests {
    private func input(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }
    private func result(_ text: String, error: Bool = false) -> ToolResult {
        ToolResult(toolUseID: "w1", text: text, isError: error)
    }

    @Test func aQuestionWithRepliesIsACard() throws {
        let card = NextSteps.card(input: try input(#"{"recap":" Skeletons are in. Nothing committed. ","ask":"Check them in the app?","actions":[{"label":"Yes, check it"},{"label":"Not now"}]}"#),
                                  result: result("Shown in the next-step box. Your closing message is your answer …"))
        #expect(card == NextStep(recap: "Skeletons are in. Nothing committed.", question: "Check them in the app?",
                                 answers: [.init(label: "Yes, check it"), .init(label: "Not now")]))
    }

    @Test func aRecapAloneDrawsNoCard() throws {
        // Like the desktop app: the recap is then the Session's status.
        #expect(NextSteps.card(input: try input(#"{"recap":"Done."}"#),
                               result: result("Nothing is pending, so the app draws no box; …")) == nil)
    }

    @Test func aCallTheAppTurnedDownOrThatFailedDrawsNoCard() throws {
        let i = try input(#"{"recap":"r","ask":"Commit?","actions":[{"action":"commit"}]}"#)
        #expect(NextSteps.card(input: i, result: result("Not shown: commit does not hold right now …")) == nil)
        #expect(NextSteps.card(input: i, result: result("boom", error: true)) == nil)
        // No result yet: drawn (the result can still turn it down).
        #expect(NextSteps.card(input: i, result: nil) != nil)
    }

    @Test func appActionsBecomeLabelsAndAppOnlyOnesAreLeftOut() throws {
        let card = NextSteps.card(input: try input(#"{"recap":"r","ask":"Next?","blocked":true,"actions":[{"action":"create_pr","label":"ignored"},{"action":"archive"},{"label":"  "},{"label":"Not yet"}]}"#),
                                  result: nil)
        #expect(card?.answers == [.init(label: "Create PR", appAction: "create_pr"), .init(label: "Not yet")])
        #expect(card?.blocked == true)
    }

    @Test func theCallIsItsOwnRowAndTakesItsResult() throws {
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"},"promptSource":"typed","origin":{"kind":"human"}}"#,
            #"{"type":"assistant","uuid":"a1","parentUuid":"u1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"b1","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"user","uuid":"r1","parentUuid":"a1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"b1","content":"ok"}]}}"#,
            #"{"type":"assistant","uuid":"a2","parentUuid":"r1","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"w1","name":"mcp__ccd_turn__wrap_up","input":{"recap":"r","ask":"q?","actions":[{"label":"Yes"}]}}]}}"#,
            #"{"type":"user","uuid":"r2","parentUuid":"a2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"w1","content":"Shown in the next-step box."}]}}"#,
        ]
        let url = FileManager.default.temporaryDirectory.appending(path: "next-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var builder = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: url).extendOutline(&builder)
        let rows = builder.rows
        guard rows.count == 3, case .toolRun(let steps, _) = rows[1], case .nextStep(let step) = rows[2] else {
            Issue.record("rows: \(rows)"); return
        }
        #expect(steps.map(\.name) == ["Bash"])
        #expect(step.toolUseID == "w1" && step.resultOffset != nil)
    }
}

@Test func ourOwnWrapUpDrawsTheSameCard() {
    #expect(NextSteps.isNextStepTool(AppToolNames.wrapUp))
    let input: JSONValue = ["recap": "Fixed it.", "ask": "Ship it?", "answers": ["Yes, ship", "Not yet"], "blocked": true]
    let card = NextSteps.card(input: input, result: nil)
    #expect(card?.answers.map(\.label) == ["Yes, ship", "Not yet"])
    #expect(card?.blocked == true)
}
