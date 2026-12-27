import AppCore
import Foundation
import GRDB
import Layouts
import Observation
import ReadModel
import Runners
import SessionIndex

/// A side chat made here that the index hasn't listed yet (ADR 0074).
struct StartingSideChat: Equatable {
    var parent: SessionID
    var question: String
    /// The parent's row it branched after (its last row when the side chat was asked).
    var anchorRow: ByteOffset?
}

/// A side chat as the panel and the transcript markers show it.
struct SideChatItem: Identifiable, Equatable {
    var id: SessionID
    var question: String
    /// Where it branched in the parent's file (a line offset; the marker goes after the row holding it).
    var anchor: ByteOffset?
}

/// Side chats (ADR 0074): the selected Session's, their tabs in the side pane, what waits in their field, and the open one's transcript.
/// Their processes are the app's, as every Session's.
@MainActor @Observable
final class SideChatStore {
    /// What it needs of the app. Asked each time: a view that reads through these observes what's behind them.
    struct Needs {
        var selected: @MainActor () -> SessionID?
        /// Whether one can start from this Session: its transcript exists, and it isn't a draft or a fork to be.
        var canStart: @MainActor (SessionID) -> Bool
        /// Makes `id` a fork of `parent` as it is now, on its settings, filed nowhere. Nothing runs yet. False: the parent has no folder.
        var fork: @MainActor (_ id: SessionID, _ parent: SessionID) -> Bool
        /// Sends a prompt, starting the process if needed. `promptRows`: how many the shown transcript has. False: it didn't
        /// go out.
        var send: @MainActor (_ id: SessionID, _ prompt: String, _ promptRows: Int) async -> Bool
        /// Gives it a title in its transcript, if its process runs.
        var rename: @MainActor (_ id: SessionID, _ title: String) async -> Void
        var runtime: @MainActor (SessionID) -> SessionRuntime?
        var driver: @MainActor (SessionID) -> any HarnessDriver
        /// The index's, else where a new Session's will be.
        var transcriptFile: @MainActor (SessionID) -> URL?
        /// The last row shown of a Session's transcript, if that's the open one.
        var lastRow: @MainActor (SessionID) -> ByteOffset?
        /// The app had this command stopped.
        var wasStopped: @MainActor (_ command: String, SessionID) -> Bool
        /// Shows an error.
        var show: @MainActor (String) -> Void
    }

    /// The selected Session's fork family's, from the index.
    private var family: [SideChatSummary] = []
    /// Where each branched in the selected Session's transcript.
    private var branchOffsets: [String: ByteOffset] = [:]
    /// The ones made here, until the index lists them.
    private var starting: [SessionID: StartingSideChat] = [:]
    /// Which Session each side chat run here belongs to (its "needs you" counts for that Session).
    private(set) var parents: [SessionID: SessionID] = [:]
    /// The open ones, by Session.
    private(set) var tabs: [SessionID: SideChatTabs] = [:]
    /// Questions being written, so each side chat's field keeps its own.
    private var drafts: [SideChatDraft: String] = [:]
    /// Text quoted for a question, waiting in the field, per Session (ADR 0110).
    private var quotes: [SessionID: String] = [:]
    /// Bumped to give the field the keyboard.
    private(set) var focusRequest = 0
    /// The open side chat's.
    private(set) var transcript: TranscriptModel?

    /// Those whose first question didn't go out (they couldn't start).
    @ObservationIgnored private var unasked: Set<SessionID> = []
    /// The Session whose last tab was closed: the tab stays while the pane slides out, then goes.
    @ObservationIgnored private var closing: SessionID?
    @ObservationIgnored private var root: String?
    @ObservationIgnored private var familyObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var recordObservation: AnyDatabaseCancellable?

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let indexer: SessionIndexer
    @ObservationIgnored private let pane: SidePaneState
    @ObservationIgnored private let needs: Needs

    init(store: SessionIndexStore, indexer: SessionIndexer, pane: SidePaneState, needs: Needs) {
        self.store = store
        self.indexer = indexer
        self.pane = pane
        self.needs = needs
    }

    // MARK: Which there are

    /// The selected Session's, oldest first: those whose branch point is in its transcript, then the ones starting here. Side chats
    /// that were opened but never asked anything are left out.
    var items: [SideChatItem] {
        guard let parent = needs.selected() else { return [] }
        var items = family.compactMap { s -> SideChatItem? in
            guard let branch = s.sideChatBranchUuid, let offset = branchOffsets[branch] else { return nil }
            // Its title may come after it's listed.
            let question = s.title == nil ? starting[s.sessionID]?.question : nil
            return SideChatItem(id: s.sessionID, question: question ?? s.question, anchor: offset)
        }
        let listed = Set(items.map(\.id))
        for (id, s) in starting where s.parent == parent && !listed.contains(id) {
            items.append(SideChatItem(id: id, question: s.question, anchor: s.anchorRow))
        }
        return items
    }

    /// The one open in the panel for the selected Session (nil: a new one).
    var openID: SessionID? {
        guard let parent = needs.selected(), let id = tabs[parent]?.active else { return nil }
        return items.contains { $0.id == id } ? id : nil
    }

    /// The selected Session's without a tab, newest first (the + menu).
    var withoutTab: [SideChatItem] {
        guard let parent = needs.selected() else { return [] }
        let open = Set(tabs[parent]?.tabs.map(\.id) ?? [])
        return items.reversed().filter { !open.contains($0.id) }
    }

    /// One started here, or one the index knows.
    func isSideChat(_ id: SessionID) -> Bool { parents[id] != nil || (try? store.session(id))??.isSideChat == true }

    /// Whether one can start from the selected Session.
    var canStart: Bool { needs.selected().map(needs.canStart) ?? false }

    // MARK: Tabs

    /// Whether the side pane shows them.
    var isPanelOpen: Bool { pane.isShown(.sideChat) }

    /// ⌘; and the Session menu: shows the side pane's Side chat tab, or closes the pane.
    func togglePanel() {
        closing = nil
        pane.toggle(.sideChat)
        if isPanelOpen { loadTranscript() }
    }

    /// The + menu's New side chat: a tab whose field asks the first question.
    func new() {
        guard let parent = needs.selected() else { return }
        closing = nil
        tabs[parent, default: SideChatTabs()].new()
        pane.show(.sideChat)
        requestFocus()
        loadTranscript()
    }

    /// Opens a side chat in the panel (a tab, or a marker in the transcript).
    func show(_ id: SessionID) {
        guard let parent = needs.selected() else { return }
        closing = nil
        let title = items.first { $0.id == id }?.question ?? "Side chat"
        tabs[parent, default: SideChatTabs()].open(id, title: title)
        pane.show(.sideChat)
        loadTranscript()
    }

    /// Closes a side chat's tab (nil: the new one's). The side chat stays: its marker and the + menu open it again.
    func closeTab(_ id: SessionID?) {
        guard let parent = needs.selected() else { return }
        drafts[SideChatDraft(parent: parent, chat: id)] = nil
        if tabs[parent, default: SideChatTabs()].close(id) {
            loadTranscript()
            return
        }
        pane.close(.sideChat)
        if pane.isOpen { tabs[parent] = nil } else { closing = parent }
    }

    /// The panel's view is gone (its tab or the pane closed).
    func panelClosed() {
        if let parent = closing { tabs[parent] = nil }
        closing = nil
        loadTranscript()
    }

    // MARK: The field

    /// Whose question the field writes: the selected Session's open side chat's, or its new one's.
    var field: SideChatDraft? { needs.selected().map { SideChatDraft(parent: $0, chat: openID) } }

    func draft(for field: SideChatDraft) -> String { drafts[field] ?? "" }
    func setDraft(_ text: String, for field: SideChatDraft) { drafts[field] = text.isEmpty ? nil : text }

    func requestFocus() { focusRequest += 1 }

    /// Ask in Side Chat, from a reply's right-click menu (ADR 0110): a new side chat, with the selection waiting in its field for the
    /// question.
    func askAbout(_ text: String) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty, let parent = needs.selected() else { return }
        new()
        quotes[parent] = text
        requestFocus()
    }

    /// Quote in the side chat panel: the selection waits in its field, for the next question there.
    func quote(_ text: String) {
        let text = QuoteText.clean(text)
        guard !text.isEmpty, let parent = needs.selected() else { return }
        quotes[parent] = text
        requestFocus()
    }

    /// The selected Session's.
    var waitingQuote: String? { needs.selected().flatMap { quotes[$0] } }

    func removeQuote() {
        guard let parent = needs.selected() else { return }
        quotes[parent] = nil
    }

    /// A question with the waiting quote in front, in the desktop app's format (`<!-- attach -->`); the quote leaves the field.
    private func takingQuote(into question: String, for parent: SessionID) -> String {
        guard let quote = quotes[parent] else { return question }
        quotes[parent] = nil
        return PromptQuotes.prompt(question, quoting: [quote], kind: .attach)
    }

    // MARK: Asking

    /// `/btw <question>`: asks in a new side chat of `parent`; without a question it opens the panel on a new one.
    func btw(_ question: String, in parent: SessionID) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { new(); return }
        tabs[parent, default: SideChatTabs()].new()
        await ask(q, from: SideChatDraft(parent: parent, chat: nil))
    }

    /// The panel's field: a follow-up in a side chat, or the first question of a new one. `field` is taken when it's asked: starting
    /// takes a while, and the user may be in another Session by then.
    func ask(_ text: String, from field: SideChatDraft) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), parent = field.parent
        guard !text.isEmpty else { return }
        if let id = field.chat {
            if unasked.contains(id) { await open(id, asking: text, of: parent) } else { await send(takingQuote(into: text, for: parent), to: id) }
            return
        }
        // A fork of the Session as it is now, under an ID chosen here; not filed in a Section (ADR 0074).
        let id = SessionLaunch.newSession().sessionID
        guard needs.canStart(parent), needs.fork(id, parent) else {
            needs.show("Couldn't start a side chat: send a first message in this Session.")
            return
        }
        started(id, of: parent, question: text)
        closing = nil
        if needs.selected() == parent {
            pane.show(.sideChat)
            loadTranscript()
        }
        await open(id, asking: text, of: parent)
    }

    /// Sends a side chat's first message. The reminder in it is what makes the index list the Session as a side chat.
    private func open(_ id: SessionID, asking text: String, of parent: SessionID) async {
        // A quote from Ask in Side Chat goes after the reminder, as the desktop app's `<!-- attach -->` (ADR 0110).
        if await send(SideChatMarker.reminder + takingQuote(into: text, for: parent), to: id) { unasked.remove(id) } else { unasked.insert(id) }
        // The title the desktop app gives side chats, written by the CLI once the process runs.
        await needs.rename(id, SideChatMarker.title(for: text))
    }

    /// A side chat was made here: it has its tab and marker before the index knows it.
    func started(_ id: SessionID, of parent: SessionID, question: String) {
        parents[id] = parent
        starting[id] = StartingSideChat(parent: parent, question: question, anchorRow: needs.lastRow(parent))
        tabs[parent, default: SideChatTabs()].asked(id, title: question)
    }

    /// Sends a message to a side chat, whichever Session is selected. False: it didn't go out.
    @discardableResult
    func send(_ prompt: String, to id: SessionID) async -> Bool {
        await needs.send(id, prompt, transcript?.sessionID == id ? transcript?.rows.filter(\.isPromptLike).count ?? 0 : 0)
    }

    func interrupt() async {
        guard let id = openID else { return }
        await needs.runtime(id)?.interrupt()
    }

    // MARK: Reading

    /// Another Session is selected: the open side chat follows it.
    func selectionChanged() {
        // Branch points are offsets in one file: another member of the family has its own.
        branchOffsets = [:]
        let record = needs.selected().flatMap { (try? store.session($0)) ?? nil }
        follow(root: record?.rootUuid)
        locateBranches()
        loadTranscript()
    }

    /// Follows the index's side chats of a fork family (they share the first user line's uuid, ADR 0039).
    func follow(root: String?) {
        guard root != self.root else { return }
        self.root = root
        family = []
        branchOffsets = [:]
        guard let root else { familyObservation = nil; return }
        let observation = ValueObservation.tracking { db in try SessionIndexStore.sideChats(db, rootUuid: root) }.removeDuplicates()
        familyObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] list in
            MainActor.assumeIsolated {
                guard let self, self.root == root else { return }
                // Side chats started here keep their place until their branch point is found (no flicker).
                self.family = list
                self.locateBranches()
            }
        }
    }

    /// Finds where each side chat branched in the selected Session's file (off the main actor). Branch points
    /// that aren't in this file (a side chat of another fork of the family) get no marker.
    private func locateBranches() {
        guard let parent = needs.selected(), let url = needs.transcriptFile(parent) else { return }
        let wanted = Set(family.compactMap(\.sideChatBranchUuid)).subtracting(branchOffsets.keys)
        guard !wanted.isEmpty else { return }
        Task {
            let found = await Task.detached(priority: .utility) { SideChatMarker.offsets(of: wanted, in: url) }.value
            guard self.needs.selected() == parent, self.needs.transcriptFile(parent) == url else { return }
            self.branchOffsets.merge(found) { $1 }
            self.loadTranscript()
        }
    }

    /// The selected Session's transcript goes on in a file with its own lines from `cut` on: side chats asked after a rewind's cut go
    /// under the last row that's left, as with Claude's.
    func transcriptCut(at cut: ByteOffset, of parent: SessionID) {
        branchOffsets = branchOffsets.mapValues { min($0, cut - 1) }
        for (side, s) in starting where s.parent == parent { starting[side]?.anchorRow = s.anchorRow.map { min($0, cut - 1) } }
    }

    /// A Session's file moved, or was made.
    func transcriptMoved(of id: SessionID) {
        if transcript?.sessionID == id { loadTranscript() }
    }

    /// Lines were added to a Session's file.
    func transcriptWritten(_ id: SessionID) {
        if let transcript, transcript.sessionID == id { Task { await transcript.refresh() } }
    }

    /// The open side chat's transcript, showing only its own conversation (not the lines it copied).
    func loadTranscript() {
        // Also while another tab shows, once this one is built: it's there when it shows again.
        guard pane.isOpen, pane.built.contains(.sideChat), let id = openID else {
            transcript?.stopWatching()
            transcript = nil
            recordObservation = nil
            return
        }
        let driver = needs.driver(id)
        // Some harnesses name a side chat's file only once they made it.
        guard transcript?.sessionID != id || driver.features.contains(.movesTranscripts)
            && driver.transcriptFile(of: id, record: nil).map({ $0 != transcript?.fileURL }) == true else { return }
        transcript?.stopWatching()
        if let record = (try? store.session(id)) ?? nil { driver.note(record) }
        guard let url = needs.transcriptFile(id) else {
            transcript = nil
            return
        }
        let t = TranscriptModel(sessionID: id, fileURL: url)
        t.isStopped = { [weak self] in self?.needs.wasStopped($0, id) == true }
        t.hiddenBefore = .max  // until its first message is found
        t.onRowsChanged = { [weak self, weak t] rows in self?.needs.runtime(id)?.reconcile(with: rows, lines: t?.recentMessageLines ?? [:]) }
        t.onRead = { [weak t] in
            guard let t, t.hiddenBefore == .max else { return }
            Task {
                guard let offset = await Task.detached(priority: .userInitiated, operation: { SideChatMarker.openingOffset(in: url) }).value else { return }
                t.hiddenBefore = offset
            }
        }
        transcript = t
        Task { await t.refresh() }
        t.startWatching()
        // A side chat started here has no file yet, so the file watcher can't follow it: its index row does,
        // like a new Session's (the projects watcher marks it dirty; it's read at once, not when idle, so it's
        // known as a side chat before the sidebar could list it).
        let observation = ValueObservation.tracking { db in try SessionRecord.fetchOne(db, key: id.rawValue) }.removeDuplicates()
        recordObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self, weak t] record in
            MainActor.assumeIsolated {
                guard let self, let t, let record, self.transcript === t else { return }
                Task { await t.refresh(size: record.size) }
                if record.dirty { Task { _ = try? await self.indexer.consume(id) } }
            }
        }
    }
}
