import AppCore
import ReadModel

/// Which of the outline's rows show. Of Task lists only the running turn's newest one, like the desktop app (ADR 0105). Of next steps the last
/// turn's last one as the card, once that turn is over, as the transcript's last row; earlier turns' stay in place as collapsed rows (ADR 0143).
/// The rows a pending rewind hides, and the lines a side chat copied, count as never written: after a rewind the turn before is the last one, and its
/// next step the card again.
struct TranscriptVisibleRows {
    var turnLive = false
    /// The user sent a prompt that isn't in the file yet: the last turn is over.
    var promptSent = false
    /// The card the user closed.
    var dismissedNextStep: ByteOffset?
    var hiddenBefore: ByteOffset = 0
    var hidden: Range<ByteOffset>?

    /// `draws`: whether an earlier turn's next step shows anything. `card`: the last turn's, if its call wasn't turned down.
    func rows(of all: [TranscriptRow], draws: (TranscriptRow) -> Bool,
              card decode: (TranscriptRow) -> NextStep?) -> (rows: [TranscriptRow], card: NextStep?) {
        // First: which turn is the last depends on it.
        let all = hiddenBefore == 0 && hidden == nil ? all : all.filter { $0.firstOffset >= hiddenBefore && hidden?.contains($0.firstOffset) != true }
        let lastPrompt = promptSent ? all.count : all.lastIndex { $0.isPromptLike } ?? -1
        var visible: [TranscriptRow] = []
        var acrossTaskList = false
        var nextStep: TranscriptRow?
        for (i, r) in all.enumerated() {
            switch r {
            // A question waiting for its answer shows as the live card, not as a row (ADR 0107).
            case .question(let step) where turnLive && step.resultOffset == nil:
                continue
            case .taskList(_, let latest) where !(turnLive && latest && i > lastPrompt):
                acrossTaskList = true
                continue
            // The last turn's next step leaves its place (the steps around it stay one group) and may end the
            // transcript as the card. An earlier turn's stays where it was, as a collapsed row (ADR 0143).
            case .nextStep where i > lastPrompt:
                nextStep = r
                acrossTaskList = true
                continue
            // One that draws no card (a recap alone, refused, failed) leaves no row either.
            case .nextStep where !draws(r):
                acrossTaskList = true
                continue
            // Step groups only a left-out Task list split are one group (ADR 0105).
            case .toolRun(let steps, false) where acrossTaskList:
                if case .toolRun(let before, false)? = visible.last {
                    visible[visible.count - 1] = .toolRun(steps: before + steps, hasError: false)
                } else {
                    visible.append(r)
                }
            default:
                visible.append(r)
            }
            acrossTaskList = false
        }
        var card: NextStep?
        if let nextStep, !turnLive, nextStep.firstOffset != dismissedNextStep, let decoded = decode(nextStep) {
            visible.append(nextStep)
            card = decoded
        }
        return (visible, card)
    }
}
