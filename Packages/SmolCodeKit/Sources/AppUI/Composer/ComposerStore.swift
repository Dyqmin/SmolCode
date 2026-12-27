import AppCore
import Foundation
import Observation
import ReadModel
import Runners

/// What waits in the composer to go with the next message, per Session: quotes, code comments, attached code and images. Also what's
/// typed there, and what others ask of its field. Which Session is shown is the caller's to say. `!` commands are `ShellCommandStore`'s.
@MainActor @Observable
final class ComposerStore {
    /// What's typed (ADR 0200). An object of its own, so typing updates only the field.
    let draft = ComposerDraft()
    /// Text to put in place of what's typed (consumed by `ComposerView`): a visual's `sendPrompt()`, a rewind, a prompt that didn't go out.
    var prefill: String?
    /// Text to add to what's typed (consumed by `ComposerView`): dictation, an `@path` mention.
    var insert: String?
    /// Bumped to give the composer the keyboard.
    private(set) var focusRequest = 0

    /// Text quoted from replies (ADR 0110).
    private var quotes: [SessionID: [String]] = [:]
    /// Comments on lines of files in the Files panel (ADR 0114).
    private var comments: [SessionID: [CodeComment]] = [:]
    /// Code attached as context from the Files panel (ADR 0117).
    private var excerpts: [SessionID: [CodeExcerpt]] = [:]
    /// Images pasted, dropped or picked (ADR 0170).
    private var images: [SessionID: [ShownImage]] = [:]
    /// Prompts that couldn't be sent, until their Session is shown again.
    @ObservationIgnored private var unsent: [SessionID: String] = [:]

    @ObservationIgnored private let onError: (String) -> Void

    init(onError: @escaping (String) -> Void) { self.onError = onError }

    func requestFocus() { focusRequest += 1 }

    // MARK: What waits

    func quotes(of id: SessionID?) -> [String] { id.flatMap { quotes[$0] } ?? [] }
    func comments(of id: SessionID?) -> [CodeComment] { id.flatMap { comments[$0] } ?? [] }
    func excerpts(of id: SessionID?) -> [CodeExcerpt] { id.flatMap { excerpts[$0] } ?? [] }
    func images(of id: SessionID?) -> [ShownImage] { id.flatMap { images[$0] } ?? [] }

    // MARK: Quotes

    /// Quote: a reply's selection waits in the composer and goes with the next message.
    func quote(_ text: String, for id: SessionID) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty else { return }
        quotes[id, default: []].append(text)
        requestFocus()
    }

    func removeQuote(at index: Int, for id: SessionID) {
        guard var list = quotes[id], list.indices.contains(index) else { return }
        list.remove(at: index)
        quotes[id] = list.isEmpty ? nil : list
    }

    // MARK: Code comments

    /// Adds a comment on `lines` of `path` (their text is `code`); empty text adds nothing.
    func addComment(path: String, lines: ClosedRange<Int>, code: String, text: String, for id: SessionID) {
        let text = PromptComments.note(text)
        guard !text.isEmpty else { return }
        comments[id, default: []].append(CodeComment(path: path, line: lines.lowerBound, lastLine: lines.upperBound, code: code, text: text))
    }

    func editComment(_ comment: CodeComment.ID, text: String, for id: SessionID) {
        let text = PromptComments.note(text)
        guard let i = comments[id]?.firstIndex(where: { $0.id == comment }) else { return }
        if text.isEmpty { removeComment(comment, for: id) } else { comments[id]?[i].text = text }
    }

    func removeComment(_ comment: CodeComment.ID, for id: SessionID) {
        guard var list = comments[id] else { return }
        list.removeAll { $0.id == comment }
        comments[id] = list.isEmpty ? nil : list
    }

    // MARK: Code attached as context

    /// Attach as Context: the selection waits in the composer and goes with the next message.
    func attachExcerpt(path: String, lines: ClosedRange<Int>, text: String, for id: SessionID) {
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        excerpts[id, default: []].append(CodeExcerpt(path: path, line: lines.lowerBound, lastLine: lines.upperBound, text: text))
        requestFocus()
    }

    func removeExcerpt(_ excerpt: CodeExcerpt.ID, for id: SessionID) {
        guard var list = excerpts[id] else { return }
        list.removeAll { $0.id == excerpt }
        excerpts[id] = list.isEmpty ? nil : list
    }

    /// Attach as Context on a file in the tree (ADR 0141): an `@path` mention goes in the composer, the desktop
    /// app's format, shown there as a token.
    func mention(file path: String) {
        insert = "@" + path + " "
        requestFocus()
    }

    // MARK: Images

    /// Images pasted, dropped or picked: they wait in the composer and go with the next message.
    func attach(_ new: [PromptImage], for id: SessionID) {
        let shown = new.compactMap(ShownImage.pending)
        if shown.count < new.count { onError("Couldn't read an image.") }
        guard !shown.isEmpty else { return }
        images[id, default: []] += shown
    }

    /// A prompt's images go back to the composer of `id` with its text (a rewind, a fork from your message; ADR 0182).
    /// One already waiting there isn't added again: a rewind undone and made again.
    func bringBack(_ old: [ShownImage], to id: SessionID) async {
        guard !old.isEmpty else { return }
        let originals = await ShownImage.originals(of: old)
        if originals.count < old.count { onError("Couldn't read an image of the message.") }
        let waiting = Self.prompts(images[id] ?? []).map(\.data)
        let shown = originals.filter { !waiting.contains($0.data) }.compactMap(ShownImage.pending)
        if !shown.isEmpty { images[id, default: []] += shown }
    }

    func removeImage(_ image: ShownImage.ID, for id: SessionID) {
        guard var list = images[id] else { return }
        list.removeAll { $0.id == image }
        images[id] = list.isEmpty ? nil : list
    }

    private static func prompts(_ shown: [ShownImage]) -> [PromptImage] {
        shown.compactMap { if case .image(let image) = $0.source { image } else { nil } }
    }

    // MARK: What couldn't be sent

    /// A prompt that didn't go out comes back to its Session: into the field if that one is shown, else once it is.
    func giveBack(_ prompt: String, _ images: [PromptImage] = [], to id: SessionID, shown: SessionID?) {
        attach(images, for: id)
        unsent[id] = [unsent[id], prompt].compactMap { $0 }.joined(separator: "\n\n")
        if shown == id { self.shown(id) }
    }

    /// The Session is shown: what couldn't be sent goes in front of what's typed, which stays.
    func shown(_ id: SessionID) {
        guard let prompt = unsent.removeValue(forKey: id) else { return }
        let command = draft.chip.map { "/" + $0.name + " " } ?? (draft.shellMode ? "!" : "")
        let typed = prefill ?? command + draft.text
        (draft.chip, draft.shellMode) = (nil, false)
        prefill = typed.allSatisfy(\.isWhitespace) ? prompt : prompt + "\n\n" + typed
    }

    // MARK: Sending

    /// The message with what waits in front: the comments before it (ADR 0114), then the replies' quotes and the attached code before
    /// those, all in the desktop app's format. They leave the composer. `folder` is the Session's, for the attached code's paths.
    func take(into message: String, for id: SessionID, folder: URL?) -> String {
        var prompt = message
        if let list = comments[id], !list.isEmpty {
            comments[id] = nil
            prompt = CodeCommentText.prompt(prompt, commenting: list)
        }
        let replies = (quotes[id] ?? []).map { PromptQuotes.Quote(kind: .reply, text: $0) }
        let code = (excerpts[id] ?? []).map { e in
            // A file outside the folder (the Session edited it, ADR 0145) is named by its absolute path already.
            let path = e.path.hasPrefix("/") ? e.path : folder.map { $0.appending(path: e.path).path } ?? e.path
            return PromptQuotes.Quote(kind: .attach, text: e.text,
                                      source: PromptQuotes.Location(path: path, line: e.line, lastLine: e.lastLine).source)
        }
        guard !replies.isEmpty || !code.isEmpty else { return prompt }
        quotes[id] = nil
        excerpts[id] = nil
        return PromptQuotes.prompt(prompt, quotes: replies + code)
    }

    /// The waiting images, for the message being sent; they leave the composer.
    func takeImages(for id: SessionID) -> [PromptImage] {
        guard let list = images[id] else { return [] }
        images[id] = nil
        return Self.prompts(list)
    }
}
