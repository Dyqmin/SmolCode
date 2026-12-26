import AppCore
import Foundation
import GRDB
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

// MARK: Side chats (ADR 0074)

extension AppModel {
    /// The selected Session's side chats, oldest first: those whose branch point is in its transcript, then
    /// the ones starting here. Side chats that were opened but never asked anything are left out.
    var selectedSideChats: [SideChatItem] {
        guard let parent = selectedSessionID else { return [] }
        var items = sideChatsOfFamily.compactMap { s -> SideChatItem? in
            guard let branch = s.sideChatBranchUuid, let offset = sideChatBranchOffsets[branch] else { return nil }
            // Its title may come after it's listed.
            let question = s.title == nil ? startingSideChats[s.sessionID]?.question : nil
            return SideChatItem(id: s.sessionID, question: question ?? s.question, anchor: offset)
        }
        let listed = Set(items.map(\.id))
        for (id, s) in startingSideChats where s.parent == parent && !listed.contains(id) {
            items.append(SideChatItem(id: id, question: s.question, anchor: s.anchorRow))
        }
        return items
    }

    /// The side chat open in the panel for the selected Session (nil: a new one).
    var openSideChat: SessionID? {
        guard let parent = selectedSessionID, let id = sideChatTabs[parent]?.active else { return nil }
        return selectedSideChats.contains { $0.id == id } ? id : nil
    }

    /// One started here, or one the index knows.
    func isSideChat(_ id: SessionID) -> Bool { sideChatParents[id] != nil || (try? store.session(id))??.isSideChat == true }

    /// Side chats can start from a Session whose transcript exists and that runs headless.
    var canStartSideChat: Bool {
        guard let id = selectedSessionID else { return false }
        return canFork(id) && pendingForks[id] == nil && drafts[id] == nil
    }

    /// ⌘; and the Session menu: shows the side pane's Side chat tab, or closes the pane.
    func toggleSideChatPanel() {
        closingSideChats = nil
        toggles.sidePane.toggle(.sideChat)
        if sideChatPanelOpen { loadSideTranscript() }
    }

    /// The + menu's New side chat: a tab whose field asks the first question.
    func newSideChat() {
        guard let parent = selectedSessionID else { return }
        closingSideChats = nil
        sideChatTabs[parent, default: SideChatTabs()].new()
        toggles.sidePane.show(.sideChat)
        sideChatFocusRequest += 1
        loadSideTranscript()
    }

    /// The selected Session's side chats without a tab, newest first (the + menu).
    var otherSideChats: [SideChatItem] {
        guard let parent = selectedSessionID else { return [] }
        let open = Set(sideChatTabs[parent]?.tabs.map(\.id) ?? [])
        return selectedSideChats.reversed().filter { !open.contains($0.id) }
    }

    /// Closes a side chat's tab (nil: the new one's). The side chat stays: its marker and the + menu open it again.
    func closeSideChatTab(_ id: SessionID?) {
        guard let parent = selectedSessionID else { return }
        sideChatDrafts[SideChatDraft(parent: parent, chat: id)] = nil
        if sideChatTabs[parent, default: SideChatTabs()].close(id) {
            loadSideTranscript()
            return
        }
        toggles.sidePane.close(.sideChat)
        if toggles.sidePane.isOpen { sideChatTabs[parent] = nil } else { closingSideChats = parent }
    }

    /// The side chat's view is gone (its tab or the pane closed).
    func sideChatPanelClosed() {
        if let parent = closingSideChats { sideChatTabs[parent] = nil }
        closingSideChats = nil
        loadSideTranscript()
    }

    /// Opens a side chat in the panel (a tab, or a marker in the transcript).
    func showSideChat(_ id: SessionID) {
        guard let parent = selectedSessionID else { return }
        closingSideChats = nil
        let title = selectedSideChats.first { $0.id == id }?.question ?? "Side chat"
        sideChatTabs[parent, default: SideChatTabs()].open(id, title: title)
        toggles.sidePane.show(.sideChat)
        loadSideTranscript()
    }

    /// `/btw <question>`: asks in a new side chat; without a question it opens the panel on a new one.
    func btw(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { newSideChat(); return }
        guard let parent = selectedSessionID else { return }
        sideChatTabs[parent, default: SideChatTabs()].new()
        await askSideChat(q)
    }

    /// The panel's field: a follow-up in the open side chat, or the first question of a new one.
    func askSideChat(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let parent = selectedSessionID else { return }
        if let id = openSideChat {
            await sendToSideChat(id, takingSideChatQuote(into: text))
            return
        }
        guard canStartSideChat, let cwd = cwd(of: parent) else {
            processStatus = "Couldn't start a side chat: send a first message in this Session."
            return
        }
        // A fork of the Session as it is now, under an ID chosen here; not filed in a Section (ADR 0074).
        let id = SessionLaunch.newSession().sessionID
        newSessions[id] = cwd
        pendingForks[id] = (parent, nil)
        sideChatParents[id] = parent
        // The Session's permission mode, as the desktop app's side chats have it (cli-facts): a fork process
        // starts in the CLI's default otherwise. Plan becomes the mode it left: the side chat answers on the
        // side, and approving a plan belongs to the Session.
        if isCodex(parent) {
            // Without a last turn: as far as the conversation is, in the middle of a turn too (ADR 0220).
            codexSessions[id] = CodexSession()
            let settings = codexTurnSettings(parent)
            codexPicks[id] = CodexPicks(mode: codexMode(parent), model: settings.model, effort: settings.effort)
        } else {
            inheritModel(from: parent, to: id)
            if let mode = sideChatMode(of: parent) { modeWanted[id] = mode }
        }
        let anchor = transcript?.sessionID == parent ? transcript?.rows.last?.firstOffset : nil
        startingSideChats[id] = StartingSideChat(parent: parent, question: text, anchorRow: anchor)
        closingSideChats = nil
        sideChatTabs[parent, default: SideChatTabs()].asked(id, title: text)
        toggles.sidePane.show(.sideChat)
        loadSideTranscript()
        // A quote from Ask in Side Chat goes after the reminder, as the desktop app's `<!-- attach -->` (ADR 0110).
        await sendToSideChat(id, SideChatMarker.reminder + takingSideChatQuote(into: text))
        // The title the desktop app gives side chats, written by the CLI once the process runs.
        let title = SideChatMarker.title(for: text)
        if let codex = runtimes[id]?.runner as? CodexRunner { try? await codex.rename(title) } else {
            try? await runtimes[id]?.claude?.renameSession(title)
        }
    }

    /// The mode a new side chat of `parent` starts in: the parent's, or for Plan the mode before it.
    func sideChatMode(of parent: SessionID) -> SessionMode? {
        guard let mode = currentMode(parent) else { return nil }
        guard mode == .plan else { return mode }
        return modeBeforePlan[parent].flatMap(SessionMode.init(cli:)) ?? modeWanted[parent]
    }

    private func sendToSideChat(_ id: SessionID, _ prompt: String) async {
        let rows = sideTranscript?.sessionID == id ? sideTranscript?.rows.filter(\.isPromptLike).count ?? 0 : 0
        do {
            let rt = try await runtimeToSend(id)
            await rt.send(prompt, promptRows: rows)
        } catch {
            processStatus = "Couldn't start the side chat: \(error)"
        }
    }

    func interruptSideChat() async {
        guard let id = openSideChat else { return }
        await runtimes[id]?.interrupt()
    }

    // MARK: Reading

    /// Called when the selection changes: the open side chat follows the Session.
    func sideChatSelectionChanged() {
        // Branch points are offsets in one file: another member of the family has its own.
        sideChatBranchOffsets = [:]
        let record = selectedSessionID.flatMap { (try? store.session($0)) ?? nil }
        observeSideChats(root: record?.rootUuid)
        locateBranches()
        loadSideTranscript()
    }

    /// Follows the index's side chats of a fork family (they share the first user line's uuid, ADR 0039).
    func observeSideChats(root: String?) {
        guard root != sideChatRoot else { return }
        sideChatRoot = root
        sideChatsOfFamily = []
        sideChatBranchOffsets = [:]
        guard let root else { sideChatObservation = nil; return }
        let observation = ValueObservation.tracking { db in try SessionIndexStore.sideChats(db, rootUuid: root) }.removeDuplicates()
        sideChatObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] list in
            MainActor.assumeIsolated {
                guard let self, self.sideChatRoot == root else { return }
                // Side chats started here keep their place until their branch point is found (no flicker).
                self.sideChatsOfFamily = list
                self.locateBranches()
            }
        }
    }

    /// Finds where each side chat branched in the selected Session's file (off the main actor). Branch points
    /// that aren't in this file (a side chat of another fork of the family) get no marker.
    func locateBranches() {
        guard let parent = selectedSessionID, let path = (try? store.session(parent))??.path else { return }
        let wanted = Set(sideChatsOfFamily.compactMap(\.sideChatBranchUuid)).subtracting(sideChatBranchOffsets.keys)
        guard !wanted.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        Task {
            let found = await Task.detached(priority: .utility) { SideChatMarker.offsets(of: wanted, in: url) }.value
            guard self.selectedSessionID == parent else { return }
            self.sideChatBranchOffsets.merge(found) { $1 }
            self.loadSideTranscript()
        }
    }

    /// The open side chat's transcript, showing only its own conversation (not the lines it copied).
    func loadSideTranscript() {
        // Also while another tab shows, once this one is built: it's there when it shows again.
        guard toggles.sidePane.isOpen, toggles.sidePane.built.contains(.sideChat), let id = openSideChat else {
            sideTranscript?.stopWatching()
            sideTranscript = nil
            sideRecordObservation = nil
            return
        }
        // A Codex side chat's file is known once Codex made it.
        guard sideTranscript?.sessionID != id || codexSessions[id]?.file.map({ $0 != sideTranscript?.fileURL }) == true else { return }
        sideTranscript?.stopWatching()
        let url: URL
        if let record = (try? store.session(id)) ?? nil {
            noteCodex(record)
            url = record.url
        } else if let file = codexSessions[id]?.file {
            url = file
        } else if let cwd = newSessions[id] {
            url = transcriptURL(cwd: cwd, id: id)
        } else {
            sideTranscript = nil
            return
        }
        let t = TranscriptModel(sessionID: id, fileURL: url)
        t.hiddenBefore = .max  // until its first message is found
        t.onRowsChanged = { [weak self, weak t] rows in self?.runtimes[id]?.reconcile(with: rows, lines: t?.recentMessageLines ?? [:]) }
        t.onRead = { [weak t] in
            guard let t, t.hiddenBefore == .max else { return }
            Task {
                guard let offset = await Task.detached(priority: .userInitiated, operation: { SideChatMarker.openingOffset(in: url) }).value else { return }
                t.hiddenBefore = offset
            }
        }
        sideTranscript = t
        Task { await t.refresh() }
        t.startWatching()
        // A side chat started here has no file yet, so the file watcher can't follow it: its index row does,
        // like a new Session's (the projects watcher marks it dirty; it's read at once, not when idle, so it's
        // known as a side chat before the sidebar could list it).
        let observation = ValueObservation.tracking { db in try SessionRecord.fetchOne(db, key: id.rawValue) }.removeDuplicates()
        sideRecordObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self, weak t] record in
            MainActor.assumeIsolated {
                guard let self, let t, let record, self.sideTranscript === t else { return }
                Task { await t.refresh(size: record.size) }
                if record.dirty { Task { _ = try? await self.indexer.consume(id) } }
            }
        }
    }
}
