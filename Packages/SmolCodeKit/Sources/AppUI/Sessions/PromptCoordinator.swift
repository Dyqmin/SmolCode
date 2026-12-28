import AppCore
import Foundation
import Git
import Observation
import ReadModel
import Runners
import SessionIndex

/// A prompt sent before its Session's runtime exists, shown at once while the process is prepared (the
/// shell's PATH, read once per launch, takes ~1 s; ADR 0171), until the runtime's own pending prompt takes over.
struct StartingPrompt: Equatable {
    let id = UUID()
    var text: String
    var images: [ShownImage] = []
}

/// Sends what the user writes: starts the Session's process if needed, puts what the agent wasn't told yet in front, and gives the message
/// back when it couldn't go out. Whose message it is was said by the caller; the selection only decides whose composer gets it back.
@MainActor @Observable
final class PromptCoordinator {
    struct Needs {
        var selected: @MainActor () -> SessionID?
        /// The Session's transcript, if it's the open one.
        var transcript: @MainActor (SessionID) -> TranscriptModel?
        var folder: @MainActor (SessionID) -> URL?
        var title: @MainActor (SessionID) -> String
        /// The message with what nested Sessions did meanwhile in front (ADR 0205).
        var addingNestedNotes: @MainActor (_ prompt: String, SessionID) -> (text: String, notes: [NestedNoteRecord])
        /// Asks a side chat run here. False: it isn't one.
        var askSideChat: @MainActor (_ prompt: String, SessionID) async -> Bool
        /// A start worked: why one couldn't before is history.
        var startWorked: @MainActor () -> Void
        /// Shows an error.
        var show: @MainActor (String) -> Void
    }

    /// Those whose process is still being prepared, in the order they were sent.
    private(set) var starting: [SessionID: [StartingPrompt]] = [:]
    /// The end of the last send that began before its process ran: the next one goes out after it.
    @ObservationIgnored private var lines: [SessionID: (id: UUID, sent: AsyncStream<Void>)] = [:]

    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let composer: ComposerStore
    @ObservationIgnored private let nested: NestedSessionsModel
    @ObservationIgnored private let commandNotes: CommandNotesStore
    @ObservationIgnored private let needs: Needs

    init(harnesses: HarnessRegistry, processes: RuntimeCoordinator, composer: ComposerStore, nested: NestedSessionsModel, commandNotes: CommandNotesStore,
         needs: Needs) {
        self.harnesses = harnesses
        self.processes = processes
        self.composer = composer
        self.nested = nested
        self.commandNotes = commandNotes
        self.needs = needs
    }

    /// Shows a prompt while its Session starts; nil: it's over.
    func show(starting prompt: StartingPrompt?, in id: SessionID) { starting[id] = prompt.map { [$0] } }

    // MARK: Sending

    /// Sends a prompt: starts (or resumes) the Session's process if needed. False: it didn't go out.
    @discardableResult
    func send(_ prompt: String, images: [PromptImage] = [], to id: SessionID) async -> Bool { await start(prompt, images: images, nil, in: id) }

    /// Starts an operation between turns; `line` is the command for it. While a turn runs the command goes back to the composer: the
    /// harness would stop the turn.
    func perform(_ operation: AgentOperation, _ line: String, args: String, in id: SessionID, isDraft: Bool) async {
        let refusal: String? = if processes[id]?.isTurnActive == true { "wait for the turn to finish, or stop it" }
            else if operation == .compact, isDraft { "there’s nothing to compact yet" } else { nil }
        if let refusal {
            needs.show("Couldn't run \(line): \(refusal).")
            composer.prefill = line
            return
        }
        await start(line, (operation, args), in: id)
    }

    /// Sends `prompt`, or starts `operation`, which `prompt` is the command for. False: it didn't go out.
    /// `givesBack`: the composer gets it then.
    @discardableResult
    private func start(_ prompt: String, images: [PromptImage] = [], _ operation: (AgentOperation, instructions: String)?, givesBack: Bool = true, in id: SessionID) async -> Bool {
        /// Starting can replace it (a draft's folder, a fork, Codex's file).
        var shown: TranscriptModel? { needs.transcript(id) }
        let hasLine = operation?.0 != .compact  // that leaves only its marker
        let row = StartingPrompt(text: prompt, images: images.compactMap(ShownImage.pending))
        func rowIsOver() {
            guard let rows = starting[id]?.filter({ $0.id != row.id }), rows.count != starting[id]?.count else { return }
            starting[id] = rows.isEmpty ? nil : rows
        }
        // Several can wait for the same start, which wakes them in any order.
        let ahead = lines[id]?.sent, me = UUID(), (sent, end) = AsyncStream<Void>.makeStream()
        let waits = ahead != nil || processes[id]?.runner.isProcessRunning != true
        if waits { lines[id] = (me, sent) }
        defer {
            end.finish()
            if lines[id]?.id == me { lines[id] = nil }
        }
        func myTurn() async { if let ahead { for await _ in ahead {} } }
        if waits {
            shown?.notePromptSent()
            if hasLine { starting[id, default: []].append(row) }
        }
        do {
            let rt = try await processes.start(id)
            await myTurn()
            needs.startWorked()
            let startsTurn = !rt.isTurnActive
            rowIsOver()  // `rt.send` shows it as its pending prompt, in the same main-actor step
            if let (operation, instructions) = operation {
                shown?.notePromptSent()  // cleared when the turn ends, line or not
                let target = operation == .review ? await reviewTarget(instructions, in: id) : nil
                await rt.perform(operation, instructions: instructions, target: target, shownAs: hasLine ? prompt : nil,
                                 promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
                if rt.failure != nil { shown?.notePromptSent(false) }
                return rt.failure == nil
            }
            // What nested Sessions did meanwhile goes along, hidden (ADR 0205).
            let (withNotes, notes) = needs.addingNestedNotes(prompt, id)
            let (text, told) = prompt.hasPrefix("/") ? (withNotes, 0) : commandNotes.adding(to: withNotes, for: id)
            nested.noteTurns[id] = nil
            if startsTurn { shown?.notePromptSent() }
            await rt.send(text, images: images, shownAs: prompt, promptRows: shown?.rows.count(where: \.isPromptLike) ?? 0)
            if rt.failure == nil { nested.remove(notes); commandNotes.delivered(told, to: id) } else {
                nested.giveBack(notes)
                if startsTurn { shown?.notePromptSent(false) }
            }
            return rt.failure == nil
        } catch {
            await myTurn()
            rowIsOver()
            shown?.notePromptSent(false)
            needs.show(error is DraftCheckoutError ? "\(error)" : "Couldn't start \(harnesses.harness(of: id).agentName): \(error)")
            if givesBack { composer.giveBack(prompt, images, to: id, shown: needs.selected()) }
            return false
        }
    }

    /// The branch or commit a review names, if git knows it in the Session's folder. Else its words say what to review: the
    /// harness would start on an unknown name all the same.
    private func reviewTarget(_ words: String, in id: SessionID) async -> ReviewTarget? {
        guard let target = ReviewTarget(words), let repo = needs.folder(id).flatMap(GitRepo.find(containing:)) else { return nil }
        return await repo.hasCommit(target.name) ? target : nil
    }

    /// A side chat's message. `promptRows`: how many its transcript shows. False: it didn't go out.
    func send(_ prompt: String, toSideChat id: SessionID, promptRows: Int) async -> Bool {
        do {
            let rt = try await processes.start(id)
            needs.startWorked()
            let (text, told) = commandNotes.adding(to: prompt, for: id)
            await rt.send(text, shownAs: prompt, promptRows: promptRows)
            if rt.failure == nil { commandNotes.delivered(told, to: id) }
            return rt.failure == nil
        } catch {
            needs.show("Couldn't start the side chat: \(error)")
            return false
        }
    }

    // MARK: Answering

    /// The user's decision on a request. A question the agent didn't wait for is answered with a message, which may have to
    /// start the process again.
    func respond(_ request: ToolPermissionRequest, _ decision: PermissionDecision, in rt: SessionRuntime) async {
        guard rt.question?.requestID == request.requestID else { return await rt.respond(request, decision) }
        rt.closeQuestion()
        guard let text = request.answerMessage(decision) else { return }
        await answer(text, in: rt.sessionID)
    }

    /// Sends an answer as a message, which may have to start the process again. False: it didn't go out. `givesBack`: the composer gets it if there was no
    /// process to send it to.
    @discardableResult
    func answer(_ text: String, givesBack: Bool = true, in id: SessionID) async -> Bool {
        if id == needs.selected() { return await start(text, nil, givesBack: givesBack, in: id) }
        if await needs.askSideChat(text, id) { return true }
        do {
            let rt = try await processes.start(id)
            await rt.send(text, promptRows: 0)
            return rt.failure == nil
        } catch {
            needs.show("Couldn't answer \(needs.title(id)): \(error)")
            if givesBack { composer.giveBack(text, to: id, shown: needs.selected()) }
            return false
        }
    }
}
