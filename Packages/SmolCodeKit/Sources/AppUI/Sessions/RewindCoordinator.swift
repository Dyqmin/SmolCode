import AppCore
import Foundation
import Observation
import ReadModel
import Runners

/// A rewind waiting for its prompt: the next launch continues from `anchor` (`--resume-session-at`), and
/// the transcript hides `hidden` until the CLI writes the new branch. For Codex `anchor` is the first turn to take away
/// (`thread/revert`), and `hidden` lasts until its new file is shown (ADR 0059).
struct PendingRewind: Equatable {
    var anchor: String
    var hidden: Range<ByteOffset>
    var promptText: String
}

/// The rewind the user is asked to confirm.
struct RewindRequest: Identifiable {
    let id = UUID()
    var session: SessionID
    var row: TranscriptRow
    var promptUUID: String?
    var anchor: String
    var text: String
    var images: [ShownImage] = []
    /// The harness saved the files as they were at this message, so code can be restored too.
    var canRestoreCode: Bool
}

/// Rewind and edit (ADRs 0059, 0170): asks, stops the idle process, restores files if wanted, and has the next prompt continue from
/// there. The harness writes nothing until that prompt.
@MainActor @Observable
final class RewindCoordinator {
    struct Needs {
        var selected: @MainActor () -> SessionID?
        /// The Session's transcript, if it's the open one.
        var transcript: @MainActor (SessionID) -> TranscriptModel?
        var folder: @MainActor (SessionID) -> URL?
        var services: @MainActor () async -> RunnerServices?
        /// The process was stopped for the rewind; what outlives a process is turned on again.
        var processStopped: @MainActor (SessionID) -> Void
        /// Sends the edited message.
        var send: @MainActor (_ text: String, [PromptImage], SessionID) async -> Void
        /// The app's status line.
        var message: @MainActor () -> String?
        var show: @MainActor (String?) -> Void
    }

    private(set) var pending: [SessionID: PendingRewind] = [:]
    var request: RewindRequest?
    /// Messages rewound to that aren't in the composer yet, as the user had left the Session.
    @ObservationIgnored private var messagesToBring: [SessionID: String] = [:]

    @ObservationIgnored private let lifecycle: SessionLifecycle
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let composer: ComposerStore
    @ObservationIgnored private let goals: GoalsModel
    @ObservationIgnored private let commandNotes: CommandNotesStore
    @ObservationIgnored private let needs: Needs

    init(lifecycle: SessionLifecycle, harnesses: HarnessRegistry, processes: RuntimeCoordinator, composer: ComposerStore, goals: GoalsModel,
         commandNotes: CommandNotesStore, needs: Needs) {
        self.lifecycle = lifecycle
        self.harnesses = harnesses
        self.processes = processes
        self.composer = composer
        self.goals = goals
        self.commandNotes = commandNotes
        self.needs = needs
    }

    subscript(_ id: SessionID) -> PendingRewind? { pending[id] }

    static let refusal = "Couldn't rewind: wait for the turn to finish, and switch back from the terminal."

    /// Rewind and Edit need the Session idle, with its transcript, and not running in the terminal (the flag
    /// is `-p` only).
    func canRewind(_ id: SessionID) -> Bool {
        // The database read last: the transcript asks on every update while a reply streams in, when a running turn
        // already says no.
        guard processes[id]?.isTurnActive != true, lifecycle.refusesRewind(id) == nil else { return false }
        return harnesses.driver(of: id).canRewind(id)
    }

    /// Where a rewind to before `row` (a prompt) continues from. Nil when it can't, with the reason shown.
    private func anchor(_ id: SessionID, before row: TranscriptRow) async -> String? {
        guard canRewind(id), let t = needs.transcript(id), let index = t.rows.firstIndex(of: row), index > 0 else {
            needs.show(Self.refusal)
            return nil
        }
        do { return try await harnesses.driver(of: id).rewindPoint(before: index, in: t) } catch {
            needs.show((error as? HarnessRefusal)?.reason ?? "Couldn't rewind: \(error)")
            return nil
        }
    }

    // MARK: Rewind

    /// Asks before rewinding to before `row` (a prompt).
    func ask(_ id: SessionID, before row: TranscriptRow) {
        guard let t = needs.transcript(id), let text = t.promptText(of: row) else { return }
        let uuid: String? = if case .prompt(let u, _) = row { u } else { nil }
        let file = t.fileURL, images = t.promptImages(of: row)
        Task {
            guard let anchor = await anchor(id, before: row) else { return }
            let restorable = if let uuid, let part = harnesses.driver(of: id).fileRestore { await part.canRestoreFiles(to: uuid, in: file) } else { false }
            request = RewindRequest(session: id, row: row, promptUUID: uuid, anchor: anchor, text: text, images: images, canRestoreCode: restorable)
        }
    }

    /// Rewinds: optionally restores the files, stops the idle process, hides the rest of the conversation and puts the message back in
    /// the composer.
    @discardableResult
    func confirm(_ r: RewindRequest, restoreCode: Bool, prefill: Bool = true) async -> Bool {
        let id = r.session
        guard canRewind(id), let folder = needs.folder(id) else {
            needs.show(Self.refusal)
            return false
        }
        let asked = needs.transcript(id)
        var stopped = false
        // Nothing starts in the Session until it's over (ADR 0233), so a prompt sent meanwhile goes on from the rewind.
        do { try await lifecycle.rewind(id) { [self] in try await rewind(r, of: asked, restoreCode: restoreCode, in: folder) { stopped = true } } } catch is SessionLifecycle.Refusal {
            needs.show(Self.refusal)
            return false
        } catch {
            needs.show("Couldn't restore code: \((error as? HarnessRefusal)?.reason ?? "\(error)")")
            if stopped { needs.processStopped(id) }  // the hold is over: a start no longer waits for the rewind, to fail with it
            return false
        }
        if let last = needs.message(), last.hasPrefix("Couldn't restore code") || last.hasPrefix("Couldn't rewind") { needs.show(nil) }
        needs.processStopped(id)
        if prefill {
            messagesToBring[id] = r.text
            if let selected = needs.selected() { self.selected(selected) }
            await composer.bringBack(r.images, to: id)
        }
        return true
    }

    /// The Session has nothing else going on meanwhile. `asked`: its transcript when the rewind was asked for. `stopped`: its process was stopped.
    private func rewind(_ r: RewindRequest, of asked: TranscriptModel?, restoreCode: Bool, in folder: URL, stopped: () -> Void) async throws {
        let id = r.session
        // The idle process goes first: restoring files is a second process on the same Session, and the
        // supervisor allows one per Session (it refused with `alreadyRunning`).
        if let rt = processes[id], rt.runner.isProcessRunning {
            commandNotes.processEnds(rt)
            await rt.runner.shutdown()
            await needs.services()?.pool.remove(id)
            stopped()
        }
        processes[id]?.clearInFlight()
        if restoreCode, let uuid = r.promptUUID, let part = harnesses.driver(of: id).fileRestore {
            guard let services = await needs.services()?.ready(for: harnesses.driver(of: id)) else { throw CancellationError() }
            guard !services.pool.isClosing else { throw RunnerPoolError.closing }  // quitting waits only for those that run
            try await part.restoreFiles(of: id, to: uuid, in: folder, services: services)
        }
        let shown = needs.transcript(id)
        // The user may have left the Session by now.
        let hidden = (shown ?? asked)?.rangeHidden(from: r.row) ?? r.row.firstOffset..<(r.row.firstOffset + 1)
        pending[id] = PendingRewind(anchor: r.anchor, hidden: hidden, promptText: r.text)
        shown?.hide(hidden)
        goals.forgetOutcomes(of: id, from: UInt64(hidden.lowerBound))
    }

    /// Undoes a rewind that hasn't been sent: the conversation shows again and continues where it was.
    /// (Restored files stay restored.)
    func undo(_ id: SessionID) {
        guard pending.removeValue(forKey: id) != nil else { return }
        messagesToBring[id] = nil
        needs.transcript(id)?.unhide()
    }

    /// The Session is shown (again): the message of a rewind that ended meanwhile goes into the composer.
    func selected(_ id: SessionID) {
        if let text = messagesToBring.removeValue(forKey: id) { composer.prefill = text }
    }

    /// The process that started continues from there.
    func taken(_ id: SessionID) {
        pending[id] = nil
        messagesToBring[id] = nil
    }

    // MARK: Edit

    /// Opens the editor, unless the message can't be rewound to: better said before the user types.
    func startEdit(_ id: SessionID, prompt row: TranscriptRow, open: @escaping () -> Void) {
        guard !harnesses.driver(of: id).features.contains(.rewindsToAnyMessage) else { return open() }
        Task { if await anchor(id, before: row) != nil { open() } }
    }

    /// Sends an edited message: rewinds the conversation (not the code) to before it, then sends the new text with
    /// the message's images (ADR 0170). An image that can't be read stops it before anything is rewound.
    func edit(_ id: SessionID, prompt row: TranscriptRow, text: String) async {
        guard let t = needs.transcript(id), let anchor = await anchor(id, before: row) else { return }
        let shown = t.promptImages(of: row)
        let images = shown.isEmpty ? [] : await ShownImage.originals(of: shown)
        guard images.count == shown.count else { return needs.show("Couldn't send the edit: an image of the message can't be read.") }
        let request = RewindRequest(session: id, row: row, promptUUID: nil, anchor: anchor, text: text, canRestoreCode: false)
        guard await confirm(request, restoreCode: false, prefill: false) else { return }
        await needs.send(text, images, id)
    }
}
