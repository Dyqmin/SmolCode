import AppCore
import Foundation
import GRDB
import Observation
import ReadModel
import SessionIndex

/// The selected Session: its row in the index, followed, and its transcript, followed and replaced when it goes on in another file. What else
/// a selection changes, and in which order, is `AppModel.select`'s.
@MainActor @Observable
final class SessionSelectionStore {
    struct Needs {
        var pendingFork: @MainActor (SessionID) -> PendingFork?
        var pendingRewind: @MainActor (SessionID) -> PendingRewind?
        /// The file a Session's transcript is in, or will be.
        var transcriptFile: @MainActor (SessionID) -> URL?
        /// Where a new Session's will be: its folder's, if it has one.
        var newTranscriptFile: @MainActor (SessionID) -> URL
        var title: @MainActor (SessionID) -> String
        /// The outline changed: its rows, and the file's lines of the last messages.
        var rowsChanged: @MainActor (SessionID, [TranscriptRow], [String: Int]) -> Void
        /// The fork family of the selected Session, by its first line.
        var rootChanged: @MainActor (String?) -> Void
        /// The file the transcript goes on in has only the lines from there on of its own.
        var transcriptCut: @MainActor (ByteOffset, SessionID) -> Void
    }

    private(set) var id: SessionID?
    /// It changes with `id`, then follows the index.
    private(set) var record: SessionRecord?
    @ObservationIgnored private let recent = RecentTranscripts()
    /// The open transcript (nil when nothing is selected).
    private(set) var transcript: TranscriptModel? {
        didSet {
            // In-flight rows reconcile whenever the outline changes, on screen or not (the Changes view may be
            // showing when the reply lands; reconciling only from the transcript view left stale rows behind).
            if let oldValue, !recent.holds(oldValue) { oldValue.saveOutline() }
            guard let t = transcript else { return }
            t.outlines = recent.outlines
            t.places = recent.places
            let id = t.sessionID
            t.isStopped = { [weak self] in self?.commandNotes.wasStopped(command: $0, in: id) == true }
            t.onRowsChanged = { [weak self, weak t] rows in self?.needs.rowsChanged(id, rows, t?.recentMessageLines ?? [:]) }
        }
    }

    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    /// The file being read to replace the shown transcript (`showMoved`): the last one asked for.
    @ObservationIgnored private var swap: (file: URL, number: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var swaps = 0

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let indexer: SessionIndexer
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let drafts: DraftStore
    @ObservationIgnored private let commandNotes: CommandNotesStore
    @ObservationIgnored private let needs: Needs

    init(store: SessionIndexStore, indexer: SessionIndexer, harnesses: HarnessRegistry, drafts: DraftStore, commandNotes: CommandNotesStore, needs: Needs) {
        self.store = store
        self.indexer = indexer
        self.harnesses = harnesses
        self.drafts = drafts
        self.commandNotes = commandNotes
        self.needs = needs
    }

    /// The Session's transcript, if it's the open one.
    func transcript(of id: SessionID) -> TranscriptModel? { transcript?.sessionID == id ? transcript : nil }

    // MARK: Selecting, in this order

    /// Another Session is the selected one. Its driver knows it from here on; the last one's transcript is still open. Returns its row.
    func change(to id: SessionID?) -> SessionRecord? {
        self.id = id
        let record = id.flatMap { try? store.session($0) }
        if let id, let record { harnesses.driver(of: id).note(record) }
        // Now, not when the observation tells: the views showed the last Session's a moment longer, then updated a second time.
        self.record = record
        return record
    }

    /// Closes the last one's transcript.
    func closeTranscript() {
        transcript?.stopWatching()
        if let transcript { recent.keep(transcript) }
        transcript = nil
        swap = nil
    }

    /// Opens the selected Session's transcript; nothing is selected any more if it's neither indexed nor new.
    func openTranscript(_ record: SessionRecord?) {
        guard let id else { return }
        guard let record else {
            if let fork = needs.pendingFork(id), let parentURL = needs.transcriptFile(fork.from) {
                // A fork before its first prompt shows the conversation it starts with: its parent's (ADR 0176).
                let t = TranscriptModel(sessionID: id, fileURL: parentURL, preview: .init(parent: fork.from, through: fork.point.lastLine))
                t.forkParentTitle = needs.title(fork.from)
                transcript = t
                Task { await t.refresh() }
            } else if drafts.newSessions[id] != nil || drafts[id] != nil {  // a new Session: its JSONL appears with the first prompt
                let file = harnesses.driver(of: id).transcriptFile(of: id, record: nil)
                transcript = TranscriptModel(sessionID: id, fileURL: file ?? needs.newTranscriptFile(id))
                if file != nil, let transcript { Task { await transcript.refresh() } }  // not in the index yet
            } else {
                self.id = nil  // unknown ID (not indexed, not new): nothing to show
                follow()
            }
            return
        }
        let file = harnesses.driver(of: id).transcriptFile(of: id, record: record) ?? record.url
        let rewind = needs.pendingRewind(id)
        let kept = recent.take(id, file: file)
        let t = kept ?? TranscriptModel(sessionID: id, fileURL: file)
        kept?.reopened(hidden: rewind?.hidden)
        if record.rootUuid != nil, !record.isSideChat, let origin = try? store.forkOrigin(of: id) {
            t.forkOrigin = origin
            t.forkParentTitle = needs.title(origin.parent)
        }
        transcript = t
        if let rewind, kept == nil { t.hide(rewind.hidden) }
    }

    /// Reads and watches an indexed Session's transcript.
    func readTranscript() {
        guard let id, let t = transcript else { return }
        // Kept from before: its rows are there already, and reading may find nothing new to tell.
        if !t.rows.isEmpty { needs.rowsChanged(id, t.rows, t.recentMessageLines) }
        Task { await t.refresh() }
        t.startWatching()
        // On its own: the rows never wait for the index, which may be reading another Session.
        Task { _ = try? await indexer.consume(id) }
    }

    /// Follows the selected Session's row in the index.
    func follow() {
        guard let id else {
            observation = nil
            record = nil
            return
        }
        let rows = ValueObservation.tracking { db in try SessionRecord.fetchOne(db, key: id.rawValue) }.removeDuplicates()
        observation = rows.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] record in
            MainActor.assumeIsolated { self?.changed(record) }
        }
    }

    private func changed(_ record: SessionRecord?) {
        // Views show nothing an append moves on its own; the transcript gets the size.
        if record?.ignoringAppends != self.record?.ignoringAppends { self.record = record }
        needs.rootChanged(record?.rootUuid)
        guard let record else { return }
        let id = record.sessionID, driver = harnesses.driver(of: id)
        if id == self.id, driver.features.contains(.movesTranscripts) {
            driver.note(record)
            if let file = driver.transcriptFile(of: id, record: record) { Task { await showMoved(to: file, of: id) } }
        }
        guard let transcript = transcript(of: id) else { return }
        if transcript.preview != nil {
            replaceForkPreview(transcript, path: record.path)
        } else {
            Task { await transcript.refresh(size: record.size) }
        }
    }

    // MARK: Another file for the open transcript

    /// A new Session's folder changed, and so where its file will be.
    func newTranscriptMoved(of id: SessionID) {
        if self.id == id { transcript = TranscriptModel(sessionID: id, fileURL: needs.newTranscriptFile(id)) }
    }

    /// The fork's first prompt made its file (ADR 0176): its own transcript replaces the parent's preview once it's
    /// read, so the conversation doesn't blink out.
    private func replaceForkPreview(_ preview: TranscriptModel, path: String) {
        guard let parent = preview.preview?.parent, !preview.isBeingReplaced else { return }
        preview.isBeingReplaced = true
        let t = TranscriptModel(sessionID: preview.sessionID, fileURL: URL(fileURLWithPath: path))
        // The parent is known here; the index's guess could pick an older Session with the same prompts. It may not have read the
        // fork's lines yet: what the preview shows is what was copied.
        let shown = preview.rows.compactMap { if case .prompt(let uuid?, _) = $0 { uuid } else { nil } }
        let copied = ((try? store.forkOrigin(of: t.sessionID)) ?? nil)?.copiedPrompts ?? []
        t.forkOrigin = ForkOrigin(parent: parent, copiedPrompts: copied.union(shown))
        t.forkParentTitle = preview.forkParentTitle
        Task {
            await t.refresh()
            guard transcript === preview else { return }
            transcript = t
            t.startWatching()
        }
    }

    /// Shows the file a Session's transcript goes on in: a new one's once its harness made it, or the one a rewind moved it to.
    /// It's read first, so the conversation doesn't blink out. Asked for another file meanwhile, it shows the last one.
    func showMoved(to file: URL, of id: SessionID) async {
        if let swap, swap.file == file { return await swap.task.value }
        // A fork's preview is replaced once its own file is read (`replaceForkPreview`).
        guard let t = transcript(of: id), t.preview == nil, t.fileURL.resolvingSymlinksInPath() != file.resolvingSymlinksInPath() else { return }
        swaps += 1
        let number = swaps
        let task = Task {
            let next = TranscriptModel(sessionID: id, fileURL: file)
            next.forkOrigin = t.forkOrigin
            next.forkParentTitle = t.forkParentTitle
            await next.refresh()
            guard swap?.number == number, transcript === t else { return }
            t.stopWatching()
            next.keepOpened(from: t)
            transcript = next
            next.startWatching()
            Task { await next.refresh() }  // what came between
            let cut = harnesses.driver(of: id).ownLinesStart(in: file)
            if cut > 0 { needs.transcriptCut(cut, id) }
        }
        swap = (file, number, task)
        await task.value
        if swap?.number == number { swap = nil }
    }

    /// Lines were added. A new Session's file appears with its first one, so the watcher starts here.
    func transcriptWritten(_ id: SessionID) {
        guard let t = transcript(of: id), t.preview == nil else { return }
        if !t.isWatching { t.startWatching() }
        Task { await t.refresh() }
    }
}
