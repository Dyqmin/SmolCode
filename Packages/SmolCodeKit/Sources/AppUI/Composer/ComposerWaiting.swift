import AppCore

/// How much waits to go with a Session's next message, of each kind. The composer and the floating one's bar go by it: a new
/// kind of attachment is counted here.
struct ComposerWaiting: Equatable {
    var comments = 0
    var images = 0
    var commands = 0
    var quotes = 0
    var excerpts = 0

    /// An empty field sends these by themselves: Claude looks at the images or the commands' output, or reads the comments as
    /// what to do (ADR 0114). Quotes and attached code need a message.
    var goesAlone: Bool { comments + images + commands > 0 }

    /// All but the comments, which the floating bar counts apart.
    var attachments: Int { images + commands + quotes + excerpts }
}

extension ComposerWaiting {
    @MainActor init(for id: SessionID?, in composer: ComposerStore, _ shell: ShellCommandStore) {
        self.init(comments: composer.comments(of: id).count, images: composer.images(of: id).count, commands: shell.attached(to: id).count,
                  quotes: composer.quotes(of: id).count, excerpts: composer.excerpts(of: id).count)
    }
}
