import AppCore
import ReadModel
import Testing
@testable import AppUI

struct TranscriptVisibleRowsTests {
    private func prompt(_ o: ByteOffset) -> TranscriptRow { .prompt(uuid: nil, offset: o) }
    private func reply(_ o: ByteOffset) -> TranscriptRow { .assistantMessage(messageID: "m\(o)", offsets: [o]) }
    private func step(_ o: ByteOffset, done: Bool = true) -> ToolStep { ToolStep(name: "Bash", callOffset: o, resultOffset: done ? o + 1 : nil) }
    private func run(_ os: ByteOffset..., failed: Bool = false) -> TranscriptRow { .toolRun(steps: os.map { step($0) }, hasError: failed) }
    private func next(_ o: ByteOffset) -> TranscriptRow { .nextStep(step: step(o)) }
    private let card = NextStep(recap: "R", question: "Q?", answers: [])

    private func shown(_ rows: [TranscriptRow], _ choice: TranscriptVisibleRows = .init(), draws: Bool = true, turnedDown: Bool = false)
        -> (rows: [TranscriptRow], card: NextStep?) {
        choice.rows(of: rows, draws: { _ in draws }, card: { _ in turnedDown ? nil : card })
    }

    @Test func theLastTurnsNextStepIsTheCardAtTheEnd() {
        let rows = [prompt(10), next(20), reply(30)]
        #expect(shown(rows).rows == [prompt(10), reply(30), next(20)] && shown(rows).card == card)
        #expect(shown(rows, .init(turnLive: true)).rows == [prompt(10), reply(30)])
        #expect(shown(rows, .init(dismissedNextStep: 20)).card == nil)
        #expect(shown(rows, turnedDown: true).rows == [prompt(10), reply(30)])
        // Sending the next prompt makes it an earlier turn's, before the prompt's line is there.
        let sent = shown(rows, .init(promptSent: true))
        #expect(sent.rows == rows && sent.card == nil)
    }

    @Test func anEarlierNextStepStaysUnlessItDrawsNothing() {
        let rows = [prompt(10), run(12), next(20), run(30), prompt(40)]
        #expect(shown(rows).rows == rows)
        // The steps around one that leaves are one group.
        #expect(shown(rows, draws: false).rows == [prompt(10), run(12, 30), prompt(40)])
    }

    @Test func aLeftOutRowJoinsOnlyStepsThatDidntFail() {
        let list = TranscriptRow.taskList(calls: [TaskListCall(name: "TaskCreate", toolUseID: nil, callOffset: 20)], isLatest: true)
        #expect(shown([prompt(10), run(12), list, run(30)]).rows == [prompt(10), run(12, 30)])
        #expect(shown([prompt(10), run(12, failed: true), list, run(30)]).rows == [prompt(10), run(12, failed: true), run(30)])
        #expect(shown([prompt(10), run(12), list, run(30)], .init(turnLive: true)).rows.count == 4)
        #expect(shown([prompt(10), run(12), list, prompt(25)], .init(turnLive: true)).rows.count == 3)  // an earlier turn's
    }

    @Test func aWaitingQuestionIsNoRowWhileItsTurnRuns() {
        let rows = [prompt(10), TranscriptRow.question(step: step(20, done: false))]
        #expect(shown(rows, .init(turnLive: true)).rows == [prompt(10)])
        #expect(shown(rows).rows == rows)
    }

    /// The card goes with its row.
    @Test func hiddenRowsTakeTheCardAlong() {
        let rows = [prompt(10), reply(20), prompt(30), next(40), reply(50)]
        let rewound = shown(rows, .init(hidden: 30..<60))
        #expect(rewound.rows == [prompt(10), reply(20)] && rewound.card == nil)
        #expect(shown(rows, .init(hiddenBefore: 30)).rows == [prompt(30), reply(50), next(40)])
    }

    /// A rewind leaves the conversation as if the hidden turn had never been: its card is gone, and the turn before is the last one again.
    @Test func aRewindBringsBackTheCardBefore() {
        let rows = [prompt(10), next(20), reply(30), prompt(40), next(50)]
        let shown = TranscriptVisibleRows(hidden: 40..<60).rows(of: rows, draws: { _ in true }, card: { NextStep(recap: "\($0.id)") })
        #expect(shown.rows == [prompt(10), reply(30), next(20)] && shown.card?.recap == "20")
        let adjacent = TranscriptVisibleRows(hidden: 40..<60).rows(of: [prompt(10), reply(15), next(20), prompt(40), next(50)], draws: { _ in true },
                                                                  card: { NextStep(recap: "\($0.id)") })
        #expect(adjacent.card?.recap == "20")
    }
}
