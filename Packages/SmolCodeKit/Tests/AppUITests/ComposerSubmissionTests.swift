import CommandSystem
import Testing
@testable import AppUI

/// What Return and the send button do with what's in the composer.
struct ComposerSubmissionTests {
    private let chip = CommandEntry(name: "compact", source: .builtIn, handler: .prompt(""))
    private let both = ComposerSubmission.Cards(offer: "offer", nextStep: "Yes")

    private func submission(_ text: String = "", chip: CommandEntry? = nil, shell: Bool = false, waiting: ComposerWaiting = .init(),
                            cards: ComposerSubmission.Cards? = nil) -> ComposerSubmission {
        ComposerSubmission(text: text, chip: chip, shellMode: shell, waiting: waiting, cards: cards)
    }

    @Test func whatsTypedGoesTrimmed() {
        #expect(submission(" Hello \n") == .message("Hello"))
        #expect(submission(" \n") == .nothing)
        #expect(submission(" a b ", chip: chip) == .command(chip, args: "a b"))
        #expect(submission("", chip: chip) == .command(chip, args: ""))
        #expect(submission(" ls ", shell: true) == .shell("ls"))
    }

    @Test func anEmptyFieldSendsWhatGoesAlone() {
        #expect(submission(waiting: .init(comments: 1)) == .message(""))
        #expect(submission(waiting: .init(images: 1)) == .message(""))
        #expect(submission(waiting: .init(commands: 1)) == .message(""))
        #expect(submission(waiting: .init(quotes: 1, excerpts: 1)) == .nothing)
        #expect(submission(shell: true, waiting: .init(images: 1)) == .nothing, "shell mode only runs commands")
    }

    /// Only from an empty field with nothing to go alone, and never on Return.
    @Test func theCardsAreAnsweredLast() {
        #expect(submission(cards: both) == .acceptOffer("offer"))
        #expect(submission(cards: .init(nextStep: "Yes")) == .answer("Yes"))
        #expect(submission(cards: nil) == .nothing)
        #expect(submission("Hello", cards: both) == .message("Hello"))
        #expect(submission(waiting: .init(images: 1), cards: both) == .message(""))
        #expect(submission(waiting: .init(quotes: 1), cards: both) == .acceptOffer("offer"))
        #expect(submission(shell: true, cards: both) == .nothing)
        #expect(submission(chip: chip, cards: both) == .command(chip, args: ""))
    }
}
