import CommandSystem
import Foundation

/// What sending does with what's in the composer.
enum ComposerSubmission: Equatable {
    case nothing
    /// Starts the Session the agent offers to start (ADR 0205); the offer's ID.
    case acceptOffer(String)
    /// The next step card's first answer, like clicking it (ADR 0143).
    case answer(String)
    case command(CommandEntry, args: String)
    /// Runs in the Session's folder (ADR 0068).
    case shell(String)
    /// With what waits. Empty when only that goes.
    case message(String)

    /// The cards an empty field answers with ⌘↩ or the send button, not with Return.
    struct Cards: Equatable {
        var offer: String?
        var nextStep: String?
    }

    /// `cards`: nil for Return.
    init(text: String, chip: CommandEntry?, shellMode: Bool, waiting: ComposerWaiting, cards: Cards?) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chip {
            self = .command(chip, args: typed)
        } else if shellMode {
            self = typed.isEmpty ? .nothing : .shell(typed)
        } else if !typed.isEmpty || waiting.goesAlone {
            self = .message(typed)
        } else if let offer = cards?.offer {
            self = .acceptOffer(offer)
        } else if let answer = cards?.nextStep {
            self = .answer(answer)
        } else {
            self = .nothing
        }
    }
}
