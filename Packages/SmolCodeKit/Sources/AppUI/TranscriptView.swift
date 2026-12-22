import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SwiftUI

/// The transcript component: `NSTableView` with cell reuse, rows rendered by SwiftUI inside reused hosting
/// cells (principles.md, "Native feel"). Only visible rows are decoded.
struct TranscriptView: View {
    var body: some View { TranscriptContent() }
}

private struct TranscriptContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let transcript = model.transcript {
            let runtime = model.runtime(for: transcript.sessionID)
            // Reading `generation` and the tail here (not in updateNSView, which Observation doesn't track)
            // re-runs updateNSView whenever either changes.
            TranscriptTable(transcript: transcript, generation: transcript.generation, editingHeight: transcript.editingHeightChanged,
                            pullRequestTitles: model.pullRequests.titlesVersion,
                            tail: tail(runtime),
                            markers: markers(transcript),
                            runtime: runtime, theme: theme, reduceMotion: model.motion.reduceMotion,
                            onOpenChange: { model.showChanges(focus: $0) },
                            intents: intents(transcript),
                            onSendPrompt: { model.composerPrefill = $0 },
                            onAnswer: { text in Task { await model.send(text) } }) { offset in
                // A fork's preview shows its parent's file: its offsets aren't the fork's (ADR 0176).
                if transcript.preview == nil { model.markSeen(transcript.sessionID, upTo: offset) }
            }
            .onAppear { runtime?.reconcile(with: transcript.rows) }
            // A running turn shows its Task list and its running step (ADR 0105), wherever it runs.
            .onChange(of: model.isTurnLive(transcript.sessionID), initial: true) { _, live in
                transcript.turnLive = live
            }
            .onChange(of: transcript.editText) { transcript.editingHeightChanged += 1 }
            .modifier(RewindConfirmation())
            .overlay {
                if transcript.rows.isEmpty, runtime?.pendingPrompt == nil, model.startingPrompts[transcript.sessionID] == nil,
                   model.drafts[transcript.sessionID] != nil {
                    NewSessionHero(id: transcript.sessionID)
                }
            }
            // Keyed by the model, not the Session: a draft's model is replaced when its folder is fixed (No folder
            // gets its scratch folder at the first prompt, ADR 0047), and the table's coordinator holds the model
            // it was made with. Keyed by Session ID, it kept reading the old, empty model.
            .id(ObjectIdentifier(transcript))
            // Runs under the toolbar and the floating composer; the scroll view insets its content instead.
            .ignoresSafeArea(.container, edges: .top)
        } else if model.sidebar.workspaces.isEmpty {
            // The first launch: the one step that fills the sidebar.
            ContentUnavailableView {
                Label("Create your first Workspace", systemImage: "square.stack.3d.up")
            } description: {
                Text("Group your repos into a Workspace to sort Sessions automatically.")
            } actions: {
                Button("New Workspace…") { model.workspaceEditor = .create }.buttonStyle(.washProminent)
            }
        } else {
            ContentUnavailableView("Select a Session", systemImage: "sidebar.left")
        }
    }
}

extension TranscriptContent {
    func intents(_ t: TranscriptModel) -> TranscriptIntents {
        let id = t.sessionID
        // A fork's preview shows its parent's conversation: forking from it forks the parent (ADR 0176).
        let forkSource = t.preview?.parent ?? id
        return TranscriptIntents(
            fork: { at, draft, images in model.forkSession(forkSource, at: at, draft: draft, images: images) },
            rewind: { row in model.requestRewind(id, before: row) },
            sendEdit: { row, text in Task { await model.edit(id, prompt: row, text: text) } },
            canRewind: model.canRewind(id),
            stopShell: { model.stopShell($0) },
            removeShell: { model.removeShell($0) },
            rerunShell: { model.rerunShell($0) },
            rerunShellCommand: { model.rerunShell(command: $0) },
            askShell: { id in Task { await model.askAboutShell(id) } },
            openPlan: { model.showPlan() },
            planComments: { model.planComments($0).count },
            decidePlan: { decision, request in Task { await model.decide(decision, on: request) } },
            openSideChat: { model.showSideChat($0) },
            openForkParent: { model.openForkParent($0) },
            quote: { model.quote($0) },
            askInSideChat: { model.askInSideChat($0) },
            openLink: { model.openLinkedFile($0) },
            linkedFile: { model.linkedFile($0)?.path },
            fileAction: { model.perform($1, onMention: $0) })
    }

    /// Side chats under the row they branched after (ADR 0074): the last row starting at or before the branch
    /// point. The open one is marked. A fork's "Forked from" line under the last row it copied (ADR 0176).
    func markers(_ t: TranscriptModel) -> RowMarkers {
        guard t.sessionID == model.selectedSessionID else { return RowMarkers() }
        var byRow: [ByteOffset: [SideChatItem]] = [:]
        for item in model.selectedSideChats {
            guard let anchor = item.anchor, let row = t.rows.last(where: { $0.firstOffset <= anchor }) else { continue }
            byRow[row.id, default: []].append(item)
        }
        let fork = t.forkPoint.flatMap { row in t.forkParent.map { ForkMarker(row: row, parent: $0, title: t.forkParentTitle) } }
        return RowMarkers(sideChats: byRow, open: model.sideChatPanelOpen ? model.openSideChat : nil, fork: fork)
    }

    func tail(_ runtime: SessionRuntime?) -> [TailRow] {
        let starting = model.selectedSessionID.flatMap { model.startingPrompts[$0] }.map { TailRow.prompt($0.text, images: $0.images) }
        guard let runtime else { return (starting.map { [$0] } ?? []) + shell }
        var rows: [TailRow] = []
        if let p = runtime.pendingPrompt { rows.append(.prompt(p, images: runtime.pendingImages)) } else if let starting { rows.append(starting) }
        // After a tool run, thinking and tool calls join it (InFlightMessage.joinsOpenRun).
        let openRun = { if case .toolRun? = model.transcript?.rows.last { true } else { false } }()
        rows += runtime.inFlight.compactMap { m -> TailRow? in
            var m = m
            m.joinsOpenRun = openRun
            return m.isEmpty ? nil : .message(m)
        }
        rows += shell
        // Approvals sit above the composer, not in the transcript (ADR 0092): answering doesn't move the text.
        return rows
    }

    /// `!` commands waiting for the next prompt (ADR 0068).
    var shell: [TailRow] {
        (model.selectedSessionID.flatMap { model.shellCommands[$0] } ?? []).map { TailRow.shell($0.snapshot) }
    }
}

/// What shows under a row: side chat markers by the row they follow and the side chat open in the panel (ADR 0074),
/// and a fork's "Forked from" line (ADR 0176).
struct RowMarkers: Equatable {
    var sideChats: [ByteOffset: [SideChatItem]] = [:]
    var open: SessionID?
    var fork: ForkMarker?

    /// The rows that show a marker.
    var rows: Set<ByteOffset> { Set(sideChats.keys).union(fork.map { [$0.row] } ?? []) }

    func forkMarker(under row: ByteOffset) -> ForkMarker? { fork?.row == row ? fork : nil }

    func signature(of row: ByteOffset) -> String {
        let side = sideChats[row].map { $0.map { $0.id.rawValue + ($0.id == open ? "*" : "") + $0.question }.joined(separator: ",") } ?? ""
        guard let fork = forkMarker(under: row) else { return side }
        return side + "|fork:" + fork.parent.rawValue + fork.title
    }
}

/// The line under the last row a fork copied: "Forked from <parent>" (ADR 0176).
struct ForkMarker: Equatable {
    var row: ByteOffset
    var parent: SessionID
    var title: String
}

struct TranscriptTable: NSViewRepresentable {
    let transcript: TranscriptModel
    let generation: Int
    /// Re-measures the prompt being edited when its text wraps differently.
    let editingHeight: Int
    /// `PullRequestsModel.titlesVersion`: replies linking a PR are built again when it moves (ADR 0177).
    var pullRequestTitles = 0
    let tail: [TailRow]
    var markers = RowMarkers()
    let runtime: SessionRuntime?
    let theme: Theme
    let reduceMotion: Bool
    /// Read here, not by `TranscriptContent`: as its input they re-ran its body (database and disk checks included) on
    /// every frame of a resize that moved the aside card's column shift.
    @Environment(\.floatingInsets) private var floatingInsets
    let onOpenChange: (String) -> Void
    /// What the action bars do (ADR 0059).
    let intents: TranscriptIntents
    /// A visual's `sendPrompt()` (ADR 0053).
    let onSendPrompt: (String) -> Void
    /// A next step card's answer (ADR 0143).
    var onAnswer: ((String) -> Void)? = nil
    /// Called when the end of the transcript is visible in the key window.
    let onSeenEnd: (ByteOffset) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(transcript: transcript) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.gridStyleMask = []
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Transcript")

        let scroll = TranscriptScrollView()
        scroll.didTile = { [weak coordinator = context.coordinator] in coordinator?.scrollViewDidTile() }
        scroll.theme = theme
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.horizontalScrollElasticity = .none  // the table is never wider than the room inside the insets
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        Self.apply(insets, to: scroll)
        context.coordinator.insets = insets
        context.coordinator.table = table
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.liveResizeStarted),
                                               name: NSWindow.willStartLiveResizeNotification, object: nil)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.liveResizeEnded),
                                               name: NSWindow.didEndLiveResizeNotification, object: nil)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.panelDragEnded),
                                               name: PanelDrag.didEnd, object: nil)
        context.coordinator.onSeenEnd = onSeenEnd
        context.coordinator.onOpenChange = onOpenChange
        context.coordinator.intents = intents
        context.coordinator.onSendPrompt = onSendPrompt
        context.coordinator.onAnswer = onAnswer
        context.coordinator.reload(scrollToEnd: true)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        if ScrollTrace.isOn {
            table.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.tableFrameChanged),
                                                   name: NSView.frameDidChangeNotification, object: table)
        }
        context.coordinator.frameLog = FrameLog(view: scroll)
        return scroll
    }

    /// The table takes the room it's given. Without this, SwiftUI sized the scroll view through Auto Layout on every
    /// layout pass (adding and removing constraints down to the rows' hosting views): a share of every frame of a resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// Another Session is shown: what was measured so far is kept, and the rest isn't measured.
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.stopMeasuring() }

    static func apply(_ insets: FloatingInsets, to scroll: NSScrollView) {
        (scroll as? TranscriptScrollView)?.floating = insets
    }

    /// The insets the scroll view applies: the overlay's width isn't one of them.
    private var insets: FloatingInsets {
        var i = floatingInsets
        i.width = 0
        return i
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        if c.insets != insets {
            let pinned = c.isAtEnd
            c.insets = insets
            Self.apply(insets, to: scroll)
            if pinned { c.scrollToEnd() }
        }
        let themeChanged = c.theme != theme  // rows are hosted views built with the theme: rebuild them
        if themeChanged { c.themeChanged() }
        c.theme = theme
        (scroll as? TranscriptScrollView)?.theme = theme
        c.reduceMotion = reduceMotion
        c.onSeenEnd = onSeenEnd
        c.runtime = runtime
        let rewindChanged = c.intents.canRewind != intents.canRewind
        c.intents = intents
        // When the rows changed, the table still counts the old ones until `reload`. Anything here that reads its
        // geometry (`isAtEnd`) lays it out against the new rows, so indexes are guarded in the data source, and
        // nothing below asks for rows by their new index before the reload.
        let reloads = c.generation != generation || rewindChanged || themeChanged
        if c.editingHeight != editingHeight {
            c.editingHeight = editingHeight
            if !reloads { c.remeasureEditing() }
        }
        if c.markers != markers, reloads {
            c.markers = markers  // the reload below redraws and re-measures every row
        } else if c.markers != markers {
            let changed = c.markers.rows.union(markers.rows)
            // Side chats arrive after the transcript: a marker under the last row makes it taller, so a view
            // at the end stays there (else the marker sat half under the composer until something re-laid out).
            let pinned = c.isAtEnd
            c.markers = markers
            c.reloadRows(changed)
            if pinned { c.scrollToEnd() }
        }
        if c.pullRequestTitles != pullRequestTitles {
            c.pullRequestTitles = pullRequestTitles
            if !reloads {
                let pinned = c.isAtEnd
                c.pullRequestTitlesChanged()
                c.reloadRows(transcript.rowsLinkingPullRequests())
                if pinned { c.scrollToEnd() }
            }
        }
        if reloads {
            c.tail = tail
            c.reload(scrollToEnd: c.isAtEnd)
        } else if c.tail != tail {
            c.updateTail(tail)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let transcript: TranscriptModel
        weak var table: NSTableView?
        var generation = -1
        var theme = Theme.default
        var reduceMotion = false
        var insets = FloatingInsets()
        var onOpenChange: (String) -> Void = { _ in }
        var intents = TranscriptIntents()
        var editingHeight = 0
        var pullRequestTitles = 0
        var onSendPrompt: (String) -> Void = { _ in }
        var onAnswer: ((String) -> Void)?
        var tail: [TailRow] = []
        var markers = RowMarkers()
        weak var runtime: SessionRuntime?
        /// Measured heights at `measuredWidth`, keyed by row id and its expansion state.
        private var heights: [RowKey: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0
        private var pendingHeightRows = IndexSet()
        private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
        /// One sizer per kind of row, each kept on its kind's views: measuring a prompt after a reply in one sizer
        /// rebuilt most of its graph.
        private var rowSizers: [String: NSHostingController<AnyView>] = [:]
        private func rowSizer(_ r: TranscriptRow) -> NSHostingController<AnyView> {
            let kind = switch transcript.content(for: r) {
            case .prompt: "prompt"; case .assistant: "reply"; case .toolRun: "tool"; default: "other"
            }
            if let s = rowSizers[kind] { return s }
            let s = NSHostingController(rootView: AnyView(EmptyView()))
            rowSizers[kind] = s
            return s
        }
        static let estimatedHeight: CGFloat = 44
        /// The last rows are always measured for real (never estimated).
        static let measuredTail = 8

        init(transcript: TranscriptModel) { self.transcript = transcript }

        /// What a row's height depends on. A value, not a string: the table asks about every row when a resize starts,
        /// and building a string per row cost a long transcript milliseconds.
        private struct RowKey: Hashable {
            let id: ByteOffset, lines: Int, isLast: Bool, hidesBar: Bool, expanded: Bool, steps: Set<Int>, editing: Bool
            let sideChats: String, changes: Int
        }

        private func key(_ r: TranscriptRow) -> RowKey {
            // The line count is part of the key: a row only changes by gaining lines (the last row while it
            // streams in, a tool result arriving), so a reload keeps every other row's measured height. Being the
            // last row is too: only the last row of a reply shows its bar, so a tool run measured as the last row
            // (bar room) kept that room once the reply's text landed after it.
            RowKey(id: r.id, lines: r.offsets.count, isLast: transcript.rows.last?.id == r.id, hidesBar: hidesBar(r),
                   expanded: transcript.expanded.contains(r.id), steps: transcript.toggledSteps[r.id] ?? [],
                   editing: transcript.editing == r.id, sideChats: markers.signature(of: r.id),
                   changes: transcript.turnChanges(for: r).count)
        }

        /// While a reply streams in, the transcript's last row doesn't show the reply bar: the streaming reply
        /// keeps that room, and the row that replaces it gets the bar (no jump when it lands).
        private var tailHasMessage: Bool { tail.contains { if case .message = $0 { true } else { false } } }
        private func hidesBar(_ r: TranscriptRow) -> Bool { tailHasMessage && transcript.rows.last?.id == r.id }

        /// Rows whose markers changed: re-measured and redrawn in place.
        func reloadRows(_ ids: Set<ByteOffset>) {
            guard let table else { return }
            let indexes = IndexSet(transcript.rows.indices.filter { ids.contains(transcript.rows[$0].id) })
            guard !indexes.isEmpty else { return }
            table.noteHeightOfRows(withIndexesChanged: indexes)
            table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
        }

        private func rowView(_ r: TranscriptRow) -> some View { rowContent(r).id(r.id) }

        /// A row's view without its identity: the sizer measures one row after another in one view graph, updated
        /// in place (by the row's identity, every measure built a whole new graph: ~2 ms for a prompt).
        private func rowContent(_ r: TranscriptRow) -> some View {
            TranscriptRowView(row: r, content: transcript.content(for: r), expanded: transcript.expanded.contains(r.id),
                              openSteps: transcript.toggledSteps[r.id] ?? [],
                              toggle: { [weak self] in self?.toggle(r) { $0.toggle(r) } },
                              toggleStep: { [weak self] i in self?.toggle(r) { $0.toggleStep(r, i) } },
                              openChange: { [weak self] path in self?.onOpenChange(path) },
                              actions: actions(for: r),
                              editing: transcript.editing == r.id ? Binding(get: { [transcript] in transcript.editText },
                                                                            set: { [transcript] in transcript.editText = $0 }) : nil,
                              hover: transcript.hover,
                              visualHeight: transcript.visualHeights[r.id],
                              onVisualHeight: { [weak self] h in self?.visualHeightChanged(r, h) },
                              sendPrompt: { [weak self] text in self?.onSendPrompt(text) },
                              answer: onAnswer.map { send in { send($0) } },
                              dismiss: { [transcript] in transcript.dismissNextStep() },
                              rerunShell: { [intents] command in intents.rerunShellCommand(command) },
                              sideChats: markers.sideChats[r.id] ?? [], openSideChatID: markers.open,
                              openSideChat: { [intents] in intents.openSideChat($0) },
                              forkedFrom: markers.forkMarker(under: r.id),
                              openForkParent: { [intents] in intents.openForkParent($0) },
                              runningStep: transcript.runningStep(of: r),
                              working: transcript.turnLive && transcript.rows.last?.id == r.id && !tailHasMessage,
                              turnChanges: transcript.turnChanges(for: r),
                              isPastNextStep: transcript.rows.last?.id != r.id)
                .readableColumn(theme, trailing: 0)
                .environment(\.replyTextRow, replyRowKey(r))
                .environment(\.replyQuoteActions, ReplyQuoteActions(quote: intents.quote, askInSideChat: intents.askInSideChat,
                                                                    openLink: intents.openLink, linkedFile: intents.linkedFile,
                                                                    fileAction: intents.fileAction,
                                                                    runShell: intents.rerunShellCommand))
        }

        /// The action bar for a row (ADR 0059): prompts get theirs; every row of a reply group reports hover,
        /// and the group's last row shows the bar.
        private func actions(for r: TranscriptRow) -> RowActions? {
            guard let index = transcript.rows.firstIndex(of: r) else { return nil }
            let t = transcript
            if case .prompt = r {
                let text = { t.promptText(of: r) ?? "" }
                let canRewind = intents.canRewind && index > 0
                return RowActions(
                    kind: .prompt, timestamp: t.timestamp(of: r),
                    copy: { Self.copy(text()) },
                    fork: { [intents] in intents.fork(t.anchor(before: index), text(), t.promptImages(of: r)) },
                    rewind: canRewind ? { [intents] in intents.rewind(r) } : nil,
                    edit: canRewind ? { [weak self] in
                        t.editText = text()
                        self?.toggle(r, animated: false) { $0.editing = r.id }
                    } : nil,
                    cancelEdit: { [weak self] in self?.toggle(r, animated: false) { $0.editing = nil } },
                    sendEdit: { [weak self, intents] in
                        let edited = t.editText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !edited.isEmpty || !t.promptImages(of: r).isEmpty else { return }
                        // No height change here: the row is hidden by the rewind right away, then the edited
                        // prompt shows as the pending prompt (one change instead of three).
                        t.editing = nil
                        intents.sendEdit(r, edited)
                    })
            }
            guard let end = transcript.groupEnd(of: index) else { return nil }
            let last = transcript.rows[end]
            return RowActions(
                kind: .reply(group: last.id, showsBar: end == index && !hidesBar(r)),
                timestamp: end == index ? t.timestamp(of: r) : nil,
                copy: { Self.copy(t.replyText(endingAt: end)) },
                fork: { [intents] in
                    guard let uuid = t.lastUUID(of: last) else { return }
                    intents.fork(uuid, nil, [])
                })
        }

        private static func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        /// The edited prompt's text wrapped onto more or fewer lines: fix its height without animation.
        func remeasureEditing() {
            guard let table, let id = transcript.editing, let index = transcript.rows.firstIndex(where: { $0.id == id }) else { return }
            heights.removeValue(forKey: key(transcript.rows[index]))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            }
        }

        /// Height of the row's SwiftUI view at the column width (wrapping included).
        private func measure(_ r: TranscriptRow, width: CGFloat) -> CGFloat {
            let sizer = rowSizer(r)
            sizer.rootView = AnyView(rowContent(r).environment(\.transcriptMeasuring, true))
            let h = ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            if let doc = replyText(r) { replyOverheads[key(r)] = h - ReplyTextCache.height(doc, width: textWidth(width)) }
            return h
        }

        /// Rows measured with a pull request link in them: its title changes how the text wraps.
        private var pullRequestRows: Set<ByteOffset> = []

        /// A pull request's title arrived: the rows linking one are measured again, the ones not decoded with the rest.
        func pullRequestTitlesChanged() {
            for r in transcript.rows where pullRequestRows.contains(r.id) {
                let k = key(r)
                replyOverheads[k] = nil
                guard let old = heights.removeValue(forKey: k), !transcript.isDecoded(r) else { continue }
                staleHeights[k] = old
            }
            if !pullRequestRows.isEmpty { measureRestSoon() }
        }

        /// Spacing and type may differ: nothing measured with the old theme holds.
        func themeChanged() {
            heights.removeAll()
            staleHeights.removeAll()
            replyOverheads.removeAll()
            staleQueue.removeAll()
            measuredWidth = 0  // the next height asked for looks for the ones kept with this theme (`invalidateHeights`)
            measureRestSoon()
        }

        /// A plain reply row's height without its text's: the same at every width, since everything else in it is one
        /// line (a collapsed thinking title, side chat markers, the files changed card, the action bar). A live
        /// resize sizes such a row from its text alone, with no SwiftUI measuring.
        private var replyOverheads: [RowKey: CGFloat] = [:]

        /// The text of a reply row sized by its text and a fixed overhead: not one with expanded thinking or
        /// unsupported blocks, whose other parts wrap.
        private func replyText(_ r: TranscriptRow) -> ReplyTextCache.Document? {
            guard ReplyRenderer.current == .appKit, transcript.isDecoded(r),
                  case .assistant(let blocks, let thinking, let unsupported) = transcript.content(for: r), unsupported.isEmpty,
                  thinking == nil || !transcript.expanded.contains(r.id) else { return nil }
            return ReplyTextCache.document(blocks, style: ReplyTextStyle(theme), row: replyRowKey(r))
        }

        /// The width a row's reply text is laid out at in a column `width` wide (`readableColumn`).
        private func textWidth(_ width: CGFloat) -> CGFloat { min(theme.readableWidth, width - 2 * theme.spacing.xl) }

        private func replyRowKey(_ r: TranscriptRow) -> String { "\(transcript.sessionID.rawValue)|\(r.id)|\(r.offsets.count)" }

        private var columnWidth: CGFloat { table?.tableColumns.first?.width ?? 600 }

        /// The width rows actually lay out at: rows sit in the readable column (`readableColumn`: at most
        /// `readableWidth` plus 24 pt margins), so any column wider than that gives the same heights. Resizing a
        /// wide window then re-measures nothing. While the scroll view tiles, the column's width before the tile.
        private var layoutWidth: CGFloat { min((widthBeforeTile ?? columnWidth).rounded(), theme.readableWidth + 48) }

        /// The column's width before the scroll view's tile going on changed it (`TranscriptScrollView.isTiling`).
        private var widthBeforeTile: CGFloat?

        /// During a live resize (or a panel resize handle's drag) only the visible rows are re-measured; the rest
        /// keep their old heights until the resize ends (`liveResizeEnded`, `panelDragEnded`). Re-measuring every
        /// row on every frame made resizing lag on long transcripts.
        private var resizePending = false
        /// The width `remeasureAll` last applied (`measuredWidth` also moves when a row is measured at a new width).
        private var remeasuredWidth: CGFloat = -1

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if !resizePending, !frozen, abs(layoutWidth - measuredWidth) > 0.5 { invalidateHeights(layoutWidth) }
            if row >= transcript.rows.count {
                let width = layoutWidth
                // A stale index (the table hasn't reloaded the changed rows yet): the reload measures it again.
                guard row - transcript.rows.count < tail.count else { return Self.estimatedHeight }
                let t = tail[row - transcript.rows.count]
                sizer.rootView = tailView(t)
                return max(ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height), 1)
            }
            let r = transcript.rows[row], k = key(r)
            if let h = heights[k] { return h }
            let isTail = row >= transcript.rows.count - Self.measuredTail
            let laidOut = liveRows.contains(row)
            // While a resize goes on, only the rows it lays out are measured (`columnResized`): any other
            // row keeps the height the table has, so nothing above what's on screen moves.
            if frozen, !isTail, !laidOut { return staleHeights[k] ?? Self.estimatedHeight }
            // Measured at another width: the old height stands in until `remeasureStale` (or showing the row) gets to it.
            if !isTail, !laidOut, let h = staleHeights[k] { return h }
            // Undecoded rows get an estimate; the real height is measured when the row is shown. Not the last
            // rows: that's where new lines land while you watch, and an estimate there shrinks the document for a
            // frame (the view jumps, then jumps back when the real height arrives).
            guard transcript.isDecoded(r) || isTail || laidOut else { return Self.estimatedHeight }
            let h = rowHeight(r, width: layoutWidth)
            heights[k] = h
            staleHeights[k] = nil
            return h
        }

        /// A row's height at `width`: a reply's from its text and its overhead (no SwiftUI measuring), else measured.
        private func rowHeight(_ r: TranscriptRow, width: CGFloat) -> CGFloat {
            if case .assistant(let blocks, _, _) = transcript.content(for: r), blocks.contains(where: \.linksPullRequest) {
                pullRequestRows.insert(r.id)
            }
            if let overhead = replyOverheads[key(r)], let doc = replyText(r) {
                return overhead + ReplyTextCache.heightInView(doc, width: textWidth(width))
            }
            return max(measure(r, width: width), 1)
        }

        /// Heights measured at another width than the current one: estimates until each row is measured again, a few
        /// at a time (`remeasureStale`), or when it's shown. Re-measuring every decoded row at once, when a resize
        /// ended or the column changed, froze the window for tens of milliseconds and more ("stale is not invalid").
        private var staleHeights: [RowKey: CGFloat] = [:]
        /// Rows to measure, the nearest to the reading position last (popped first).
        private var staleQueue: [Int] = []
        private var remeasureScheduled = false

        /// The layout width changed: every height so far becomes an estimate.
        private func invalidateHeights(_ width: CGFloat) {
            staleHeights.merge(heights) { _, measured in measured }
            heights.removeAll()
            measuredWidth = width
            useKeptHeights()
        }

        /// Takes the heights kept from the last time this transcript was shown, if they still hold.
        private func useKeptHeights() {
            guard let kept = Self.kept(for: transcript), kept.width == measuredWidth, kept.theme == theme,
                  kept.pullRequests == PullRequestDirectory.shared.version else { return }
            heights.merge(kept.heights) { measured, _ in measured }
            pullRequestRows.formUnion(kept.pullRequestRows)
            staleHeights = staleHeights.filter { heights[$0.key] == nil }
        }

        /// The heights measured in a transcript, kept for the next time it's shown: its model and its
        /// table are made anew on every switch, and measuring every row again cost ~0.3 s of CPU each time.
        private struct KeptHeights {
            let file: URL, readOffset: ByteOffset
            let width: CGFloat, theme: Theme, pullRequests: Int
            let heights: [RowKey: CGFloat], pullRequestRows: Set<ByteOffset>
        }
        /// The last transcripts measured, newest first.
        private static var kept: [KeptHeights] = []

        private static func kept(for transcript: TranscriptModel) -> KeptHeights? {
            // A file shorter than it was has been rewritten: its rows are others.
            kept.first { $0.file == transcript.fileURL && $0.readOffset <= transcript.readOffset }
        }

        private var hadRows = false

        func stopMeasuring() {
            restTimer?.cancel()
            staleQueue.removeAll()
            if measuredWidth > 0, !frozen, !resizePending { keepHeights() }
        }

        private func keepHeights() {
            Self.kept.removeAll { $0.file == transcript.fileURL }
            // Not a visual's: its height is reported by its page, each time it's shown.
            let visuals = transcript.visualHeights
            Self.kept.insert(KeptHeights(file: transcript.fileURL, readOffset: transcript.readOffset, width: measuredWidth, theme: theme,
                                         pullRequests: PullRequestDirectory.shared.version,
                                         heights: heights.filter { visuals[$0.key.id] == nil }, pullRequestRows: pullRequestRows), at: 0)
            if Self.kept.count > 8 { Self.kept.removeLast() }
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            // Inside a tile the column passes through a width it doesn't keep (`TranscriptScrollView.isTiling`).
            // Handled there, the rows on screen were measured at it for nothing, every height went stale, and visible
            // replies' text views were left wrapping at it (`heightInView`). The change is handled once the tile is done.
            if (table?.enclosingScrollView as? TranscriptScrollView)?.isTiling == true {
                if widthBeforeTile == nil {
                    widthBeforeTile = (notification.userInfo?["NSOldWidth"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? columnWidth
                }
                return
            }
            columnResized()
        }

        /// A tile is done: a change it made to the column is handled now, at the column's final width.
        func scrollViewDidTile() {
            guard let old = widthBeforeTile else { return }
            widthBeforeTile = nil
            if abs(columnWidth - old) > 0.5 { columnResized() }
        }

        private func columnResized() {
            guard let table else { return }
            let width = layoutWidth
            // A panel resize handle's drag counts as a live resize: AppKit doesn't see it as one (ADR 0157).
            if table.inLiveResize || table.window?.inLiveResize == true || PanelDrag.isActive {
                guard abs(width - measuredWidth) > 0.5 || resizePending else { return }
                if !frozen { freezeHeights() }
                // What the user reads stays put for the whole resize: the end (the visible rows growing pushed it
                // under the composer until the resize ended) or the top visible row.
                let anchor = liveAnchor ?? currentAnchor()
                liveAnchor = anchor
                resizePending = true
                let visible = table.rows(in: table.visibleRect)
                let range = IndexSet(integersIn: visible.lowerBound..<min(visible.upperBound + 1, table.numberOfRows))
                liveRows = range
                for i in range where i < transcript.rows.count {
                    let r = transcript.rows[i], k = key(r)
                    // A reply: its overhead and its text's height, laid out by its own text view (which then has no
                    // layout left to do at this width). Anything else goes through the sizer.
                    if replyOverheads[k] != nil, replyText(r) != nil {
                        heights[k] = rowHeight(r, width: width)
                    } else {
                        heights.removeValue(forKey: k)
                    }
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: range)
                }
                restore(anchor)
                return
            }
            // Rows lay out at `layoutWidth`, capped at the readable column: a wider or narrower column above the cap
            // (the window zoomed or tiled, the sidebar or the aside card toggled, the card's shift) changes no
            // height. Re-measuring anyway cost ~0.9 s per change once a long transcript had been read.
            guard abs(width - remeasuredWidth) > 0.5 || resizePending else { return }
            remeasureAll(width: width)
        }

        /// Every row at the new width, keeping what the user reads in place (or the end, if they were there).
        private func remeasureAll(width: CGFloat, anchor given: ReadingAnchor? = nil) {
            guard let table else { return }
            // A column change comes from inside the window's frame change, and the scroll view then puts its clip
            // view back at the old origin: a different place in the re-measured document (narrowing the window and
            // widening it back landed ~40 rows away). So the anchor is restored again once that layout is done, and
            // a second change before then (the aside card's inset follows the window's) keeps the first anchor.
            let anchor = given ?? pendingAnchor ?? currentAnchor()
            invalidateHeights(width)
            remeasuredWidth = width
            // Now: the rows on screen (and a screen's worth around them). The rest keep their old heights until
            // `remeasureStale` gets to them, nearest first. The table's tail rows too (streaming, pending): a table
            // rebuilt while the window lays out (back from the Changes view) measured them at a provisional width,
            // leaving gaps until something else re-measured them.
            let rows = transcript.rows.count
            let visible = table.rows(in: table.visibleRect.insetBy(dx: 0, dy: -table.visibleRect.height))
            // Both clamped. A running Session's tail (its prompt, the reply streaming in, measured at a provisional width
            // when the table is first made) can fill everything around the end, so the visible rows start past the last
            // transcript row: opening a Session while it worked trapped here. And until `reload` the table can count fewer
            // rows than the transcript.
            var now = IndexSet(integersIn: rows..<max(rows, table.numberOfRows))
            now.insert(integersIn: min(visible.lowerBound, rows)..<min(visible.upperBound, rows))
            for i in now where i < rows {
                let r = transcript.rows[i]
                guard transcript.isDecoded(r) else { continue }
                heights[key(r)] = rowHeight(r, width: width)
                staleHeights[key(r)] = nil
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: now)
            }
            restore(anchor)
            queueStale(around: visible.lowerBound)
            if pendingAnchor == nil {
                pendingAnchor = anchor
                DispatchQueue.main.async { [weak self] in
                    guard let self, let anchor = self.pendingAnchor else { return }
                    self.pendingAnchor = nil
                    self.restore(anchor)
                    self.trace("remeasured")
                }
            }
        }

        /// Queues the decoded rows whose heights are stale, nearest `center` first, and starts re-measuring them.
        private func queueStale(around center: Int) {
            let rows = transcript.rows
            let stale = rows.indices.filter { staleHeights[key(rows[$0])] != nil && transcript.isDecoded(rows[$0]) }
            staleQueue = stale.sorted { abs($0 - center) > abs($1 - center) }  // popped from the end: nearest first
            scheduleRemeasure()
            measureRestSoon()
        }

        /// Whether every row was measured at the current width (`measureRest`).
        private(set) var isMeasured = false
        private var restTimer: DispatchWorkItem?
        /// How long the transcript is left alone before the rows never shown are measured: a Session just opened shows
        /// first, and a string of column changes measures them once.
        var restDelay = 0.3

        /// Queues every row without a height, once things are quiet. Rows never shown counted as `estimatedHeight`, a
        /// tenth of a long reply: the document grew as they were scrolled into view, and the scroller's knob shrank and
        /// slipped away from where the user was.
        private func measureRestSoon() {
            isMeasured = false
            restTimer?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.measureRest() }
            restTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + restDelay, execute: work)
        }

        private func measureRest() {
            restTimer = nil
            guard let table, !frozen, !resizePending else { return }  // `thawHeights` asks again
            // The table's own guesses (an average) for rows it hasn't asked about go first, so that every change from
            // here on is one noted below, with the reading position kept.
            let anchor = currentAnchor(changing: IndexSet())
            askEveryHeight()
            restore(anchor)
            let center = table.rows(in: table.visibleRect).lowerBound
            staleQueue = transcript.rows.indices.sorted { abs($0 - center) > abs($1 - center) }
            measuringRest = true
            scheduleRemeasure()
        }
        private var measuringRest = false

        private func scheduleRemeasure() {
            if measuringRest, staleQueue.isEmpty {
                measuringRest = false
                isMeasured = restTimer == nil
                if isMeasured { keepHeights() }
            }
            guard !remeasureScheduled, !staleQueue.isEmpty else { return }
            remeasureScheduled = true
            DispatchQueue.main.async { [weak self] in self?.remeasureStale() }
        }

        /// Measures queued rows for at most a few milliseconds (then again on the next turn of the run loop), keeping
        /// what the user reads in place: the document's offscreen heights settle over a few frames, with no freeze.
        /// Waits while a live resize goes on (even one that keeps the width).
        private func remeasureStale() {
            remeasureScheduled = false
            guard let table, !resizePending, !frozen else { return }
            let start = CACurrentMediaTime(), width = layoutWidth
            var changed = IndexSet()
            while let i = staleQueue.popLast() {
                if CACurrentMediaTime() - start > 0.004 { staleQueue.append(i); break }
                guard i < transcript.rows.count else { continue }
                let r = transcript.rows[i], k = key(r)
                guard heights[k] == nil else { continue }
                let old = staleHeights.removeValue(forKey: k) ?? Self.estimatedHeight
                let h = transcript.withContent(of: r) { rowHeight(r, width: width) }
                heights[k] = h
                if abs(h - old) > 0.5 { changed.insert(i) }
            }
            if !changed.isEmpty {
                let anchor = currentAnchor(changing: changed)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: changed)
                }
                restore(anchor)
            }
            scheduleRemeasure()
        }

        /// What the user reads: the end, or the first visible row and how far its top sits above the clip's.
        private enum ReadingAnchor { case end, row(Int, offset: CGFloat) }
        private var pendingAnchor: ReadingAnchor?
        /// What a live resize keeps in place, from its first re-measure to the one when it ends.
        private var liveAnchor: ReadingAnchor?

        private func currentAnchor() -> ReadingAnchor {
            guard let table, let clip = table.enclosingScrollView?.contentView, !isAtEnd else { return .end }
            let row = table.rows(in: table.visibleRect).lowerBound
            guard row < table.numberOfRows else { return .end }
            return .row(row, offset: table.rect(ofRow: row).minY - clip.bounds.minY)
        }

        /// What stays put while `rows` change height: the first visible row that isn't one of them. Holding the top row
        /// when it was the one growing (a row just scrolled into view from above) pushed down everything the user was
        /// reading. The end only when it's exactly there: a scroll that has just left it isn't pulled back.
        private func currentAnchor(changing rows: IndexSet) -> ReadingAnchor {
            guard let table, let scroll = table.enclosingScrollView else { return .end }
            let clip = scroll.contentView.bounds
            if abs(table.frame.maxY + scroll.contentInsets.bottom - clip.maxY) <= 1 { return .end }
            let visible = table.rows(in: table.visibleRect)
            let shown = visible.lowerBound..<max(visible.lowerBound, min(visible.upperBound, table.numberOfRows))
            guard let row = shown.first(where: { !rows.contains($0) }) ?? shown.first else { return .end }
            return .row(row, offset: table.rect(ofRow: row).minY - clip.minY)
        }

        private func restore(_ anchor: ReadingAnchor) {
            guard let table, let scroll = table.enclosingScrollView else { return }
            switch anchor {
            case .end:
                scrollToEnd()
            case .row(let row, let offset):
                guard row < table.numberOfRows else { return }
                let y = table.rect(ofRow: row).minY - offset
                guard abs(scroll.contentView.bounds.minY - y) > 0.5 else { return }
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }

        @objc func liveResizeStarted(_ note: Notification) {
            guard !frozen, let window = table?.window, note.object as? NSWindow === window else { return }
            freezeHeights()
        }

        @objc func liveResizeEnded(_ note: Notification) {
            guard let window = table?.window, note.object as? NSWindow === window else { return }
            thawHeights()
        }

        @objc func panelDragEnded(_ note: Notification) { thawHeights() }

        /// Rows keep their heights while a resize goes on, but for the ones it lays out (ADR 0161): the table is made
        /// to ask about every row now, and gets the same answers until the resize ends.
        private var frozen = false
        /// The rows the resize lays out at its current width: the ones on screen.
        private var liveRows = IndexSet()

        private func freezeHeights() {
            guard let table else { return }
            let anchor = liveAnchor ?? currentAnchor()
            liveAnchor = anchor
            frozen = true
            // NSTableView asks about a few hundred rows and estimates the rest from their average, then asks about a
            // stretch of rows when it first needs one (a row's rect, tiling): each answer moves every row after it.
            // In a long transcript a resize landed on such a stretch: the document grew by tens of thousands of
            // points under a still scroll position, and the table made (and measured) the rows it then showed, from
            // the middle of the transcript, for seconds. Asked now, while it only looks heights up, it has nothing
            // left to ask. (`rect(ofRow:)` has it ask about a stretch of about 200 rows around the one asked for.)
            askEveryHeight()
            restore(anchor)
        }

        private func askEveryHeight() {
            guard let table else { return }
            let rows = table.numberOfRows
            for row in stride(from: 0, to: rows, by: 100) { _ = table.rect(ofRow: row) }
            if rows > 0 { _ = table.rect(ofRow: rows - 1) }
        }

        private func thawHeights() {
            guard frozen else { return }
            frozen = false
            liveRows = []
            let anchor = liveAnchor
            liveAnchor = nil
            guard resizePending else {
                if let anchor { restore(anchor) }
                scheduleRemeasure()  // stale rows waited for the resize
                if !isMeasured { measureRestSoon() }
                return
            }
            resizePending = false
            remeasureAll(width: layoutWidth, anchor: anchor)
        }

        /// To the very end of the document. (`scrollRowToVisible` on the last row only brings its top into view
        /// when it's taller than the viewport: a long reply streaming in stopped following, then jumped at the end.)
        func scrollToEnd() {
            guard let table, let scroll = table.enclosingScrollView else { return }
            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let y = max(table.frame.maxY - clip.bounds.height + insets.bottom, -insets.top)
            guard abs(clip.bounds.minY - y) > 0.5 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }

        var isAtEnd: Bool {
            guard let table, let clip = table.enclosingScrollView?.contentView else { return true }
            return clip.bounds.maxY >= table.bounds.height - 40
        }

        func reload(scrollToEnd: Bool) {
            guard let table else { return }
            let old = generation
            generation = transcript.generation
            // Heights stay: they're keyed by row and line count (`key`), so unchanged rows don't fall back to the
            // estimate and jump (an edit or a rewind reloads the whole table).
            if heights.count > 4 * max(transcript.rows.count, 50) { heights.removeAll() }
            if staleHeights.count > 4 * max(transcript.rows.count, 50) { staleHeights.removeAll() }
            // While every row is being measured the queue goes on: started over on each new line, it might never finish.
            if !staleQueue.isEmpty, !measuringRest { queueStale(around: table.rows(in: table.visibleRect).lowerBound) }
            // NSTableView forgets every row's height on a reload and estimates again the rows it hasn't asked about
            // (all but a few hundred), so the clip view's origin then lands somewhere else: what the user reads is put
            // back (ADR 0161). New lines arrive while a turn runs, so this was a jump for anyone reading further up.
            let anchor = currentAnchor()
            // The table asks for heights before the file is read, when it can't tell yet whether the kept ones hold.
            let isFirstRead = !hadRows && !transcript.rows.isEmpty
            if isFirstRead {
                hadRows = true
                useKeptHeights()
            }
            table.reloadData()
            if frozen {
                // A resize goes on: the table is made to ask about every row again, what the user reads kept in place.
                frozen = false
                freezeHeights()
            }
            if old == -1 || isFirstRead { measureRestSoon() }
            defer { trace("reload") }
            if scrollToEnd || old == -1 {
                self.scrollToEnd()
                DispatchQueue.main.async { [weak self] in self?.scrolled() }
            } else if !frozen {
                restore(anchor)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { transcript.rows.count + tail.count }

        private func tailView(_ row: TailRow) -> AnyView {
            AnyView(tailContent(row).readableColumn(theme, trailing: 0))
        }

        private func tailContent(_ row: TailRow) -> AnyView {
            switch row {
            case .prompt(let text, let images):
                // With the room of the prompt's hover bar (hidden), like the row that replaces it: no jump.
                AnyView(TranscriptRowView(row: .prompt(uuid: nil, offset: 0), content: .prompt(text: text, timestamp: nil, images: images),
                                          expanded: false, openSteps: [], toggle: {}, toggleStep: { _ in },
                                          actions: RowActions(kind: .prompt, timestamp: nil, copy: {}, fork: {}, placeholder: true)))
            case .message(let m):
                AnyView(InFlightRowView(message: m))
            case .shell(let s):
                AnyView(ShellRunView(run: s.run, running: s.running, note: s.note, attached: s.canRun,
                                     onStop: s.running ? { [weak self] in self?.intents.stopShell(s.id) } : nil,
                                     onRemove: { [weak self] in self?.intents.removeShell(s.id) },
                                     startedAt: s.startedAt, duration: s.duration,
                                     onRerun: s.canRun ? { [weak self] in self?.intents.rerunShell(s.id) } : nil,
                                     onAsk: s.canRun ? { [weak self] in self?.intents.askShell(s.id) } : nil)
                    .padding(.vertical, theme.spacing.s))
            case .request(let r):
                AnyView(ApprovalCardView(request: r, reason: reason(for: r), respond: { [weak self] decision in
                    guard let rt = self?.runtime else { return }
                    Task { await rt.respond(r, decision) }
                }, plan: r.isPlanApproval ? PlanCardActions(
                    open: { [weak self] in self?.intents.openPlan() },
                    commentCount: { [weak self] in self?.intents.planComments(r.requestID) ?? 0 },
                    decide: { [weak self] in self?.intents.decidePlan($0, r) }) : nil))
            }
        }

        /// The agent's reason: the text streamed just before the request, else Bash's description.
        private func reason(for r: ToolPermissionRequest) -> String? {
            runtime?.inFlight.last(where: { !$0.text.isEmpty })?.text ?? r.description
        }

        /// Streaming updates touch only the tail rows; persisted rows keep their cells and heights.
        func updateTail(_ new: [TailRow]) {
            guard let table else { tail = new; return }
            let pinned = isAtEnd
            let base = transcript.rows.count
            let oldCount = tail.count
            let hadMessage = tailHasMessage
            // The same rows with new content (a reply streaming in): their cells get it in place. Reloading them made
            // AppKit rebuild the row's key view loop and lay the cell out at once, at its old height, before the
            // height changed and it was laid out again.
            if oldCount == new.count, zip(tail, new).allSatisfy({ $0.id == $1.id }) {
                let old = tail
                tail = new
                let changed = IndexSet(new.indices.filter { old[$0] != new[$0] }.map { base + $0 })
                guard !changed.isEmpty else { return }
                for row in changed {
                    (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? HostingCell)?
                        .set(tailView(new[row - base]).id(new[row - base].id))
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: changed)
                }
                if pinned { scrollToEnd() }
                trace("tail")
                return
            }
            tail = new
            if oldCount != new.count {
                table.noteNumberOfRowsChanged()
            }
            // The last row's reply bar shows again (or hides) when a streaming reply comes or goes.
            if hadMessage != tailHasMessage, let last = transcript.rows.last {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    reloadRows([last.id])
                }
            }
            let range = IndexSet(integersIn: base..<(base + new.count))
            table.reloadData(forRowIndexes: range, columnIndexes: [0])
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: range)
            }
            // Anchored scroll: stay at the end if the user was there; otherwise don't move what they're reading.
            if pinned { scrollToEnd() }
            trace("tail")
        }



        var onSeenEnd: ((ByteOffset) -> Void)?
        /// Frame timing while the transcript is shown (`-frameLogPath`, debug).
        var frameLog: FrameLog?

        /// lastSeenOffset advances only when the end is actually on screen in the key window (read-model.md).
        @objc func tableFrameChanged() { trace("frame") }

        /// One line of the scroll trace (`-scrollTracePath`, debug): where the end and the last prompt are.
        private var shownPending = false

        func trace(_ event: String) {
            guard ScrollTrace.isOn, let table, let scroll = table.enclosingScrollView else { return }
            // Plus one "shown" sample after this run loop pass: the state that was committed to the screen.
            if event != "shown", !shownPending {
                shownPending = true
                DispatchQueue.main.async { [weak self] in
                    self?.shownPending = false
                    self?.trace("shown")
                }
            }
            let clip = scroll.contentView.bounds
            let gap = table.frame.maxY + scroll.contentInsets.bottom - clip.maxY
            let lastPrompt = transcript.rows.lastIndex { if case .prompt = $0 { true } else { false } }
            let promptY = lastPrompt.map { table.rect(ofRow: $0).minY - clip.minY }
            // The row at the top of the reading area (below the top inset) and how far its top sits above it.
            let readTop = clip.minY + scroll.contentInsets.top
            let top = table.row(at: NSPoint(x: 1, y: readTop))
            ScrollTrace.write(event: event, rows: transcript.rows.count, tail: tail.map(\.id), docHeight: table.frame.height,
                              clipY: clip.minY, gapBelowEnd: gap, lastPrompt: lastPrompt, lastPromptY: promptY,
                              top: top, topY: top >= 0 ? readTop - table.rect(ofRow: top).minY : 0)
        }

        @objc func scrolled() {
            trace("scroll")
            guard isAtEnd, table?.window?.isKeyWindow == true, generation == transcript.generation else { return }
            onSeenEnd?(transcript.readOffset)
        }

        private func flushHeights() {
            guard let table, !pendingHeightRows.isEmpty else { return }
            let rows = pendingHeightRows.filteredIndexSet { $0 < transcript.rows.count }
            pendingHeightRows.removeAll()
            // What the user reads stays put: rows the table showed just above the screen (it prepares a little more
            // than what's visible) change height too, and moved everything below them. During a resize, where the
            // resize keeps it.
            let anchor = (frozen ? liveAnchor : nil) ?? currentAnchor(changing: rows)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: rows)
            }
            restore(anchor)
            trace("heights")
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id = NSUserInterfaceItemIdentifier("TranscriptCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCell) ?? HostingCell(identifier: id)
            if row >= transcript.rows.count {
                guard row - transcript.rows.count < tail.count else { cell.set(EmptyView()); return cell }
                let t = tail[row - transcript.rows.count]
                cell.set(tailView(t).id(t.id))
                return cell
            }
            let r = transcript.rows[row]
            cell.set(rowView(r))
            if heights[key(r)] == nil {
                // It was laid out with an estimate (or a height from another width): measure now and fix the height
                // after this pass.
                heights[key(r)] = rowHeight(r, width: layoutWidth)
                staleHeights[key(r)] = nil
                pendingHeightRows.insert(row)
                DispatchQueue.main.async { [weak self] in self?.flushHeights() }
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        /// An HTML visual reported its content height: re-measure that row without animation.
        private func visualHeightChanged(_ row: TranscriptRow, _ height: CGFloat) {
            guard abs((transcript.visualHeights[row.id] ?? 0) - height) > 1 else { return }
            transcript.visualHeights[row.id] = height
            heights.removeValue(forKey: key(row))
            guard let table, let index = transcript.rows.firstIndex(of: row) else { return }
            let pinned = isAtEnd
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            }
            if pinned { scrollToEnd() }
        }

        private func toggle(_ row: TranscriptRow, animated: Bool = true, _ change: (TranscriptModel) -> Void) {
            change(transcript)
            heights.removeValue(forKey: key(row))
            guard let table, let index = transcript.rows.firstIndex(of: row) else { return }
            let indexes = IndexSet(integer: index)
            // Height changes run with the one spring, or instantly under Reduce Motion (layouts.md).
            if animated, let spring = theme.spring.caAnimation(keyPath: "bounds", reduceMotion: reduceMotion) {
                // The cell on screen gets the new content in place, outside the animation. Reloading the row
                // inside it swapped in a new cell: the row faded out and back in above the expanding block.
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? HostingCell {
                    cell.set(rowView(row))
                    cell.layoutSubtreeIfNeeded()
                } else {
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = spring.settlingDuration
                    ctx.allowsImplicitAnimation = true
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            }
        }
    }
}

/// The transcript's scroll view. It runs under the floating header and composer (top and bottom content insets) and
/// keeps its readable column clear of the aside card (ADR 0103) with a trailing content inset: the column's shift at
/// the scroll view's own width (`AsideRoom.columnShift`), worked out each time it tiles, so a resize sets the inset and
/// lays the table out once. The scroller stays at the edge.
final class TranscriptScrollView: NSScrollView {
    var floating = FloatingInsets() { didSet { if floating != oldValue { tile() } } }
    var theme = Theme.default { didSet { if theme != oldValue { tile() } } }
    /// Called when a tile is done, the table at its final width (`Coordinator.scrollViewDidTile`).
    var didTile: (@MainActor () -> Void)?
    /// Inside a tile the clip view takes its new frame before its new insets, so the table first passes through a width it
    /// doesn't keep: the new frame less the old insets (776 → 146 → 776 pt when the Files panel opens beside a wide
    /// Session, 776 → 771 → 776 on a 5 pt step of a live resize narrowing a wide window).
    var isTiling: Bool { tiling > 0 }
    private var tiling = 0
    private var applying = false

    override func tile() {
        guard !applying else { return }  // the inset change below tiles once, after it
        tiling += 1
        defer {
            tiling -= 1
            if tiling == 0 { didTile?() }
        }
        let shift = AsideRoom.columnShift(width: frame.width, reserve: floating.trailing, theme: theme)
        // Never wider than the readable column with its margins, centered by the insets: above that width a resize
        // only moves the clip view's bounds, and no row is resized, laid out or moved (they re-centered on every
        // frame). Below it the table takes the width there is and its rows reflow. A legacy scroller (scroll bars always
        // shown, e.g. with a mouse attached) takes its width from the clip view, inside which the insets apply.
        let scroller = hasVerticalScroller && scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: verticalScroller?.controlSize ?? .regular, scrollerStyle: .legacy) : 0
        let room = frame.width - scroller - shift, column = theme.readableWidth + 2 * theme.spacing.xl
        let scale = window?.backingScaleFactor ?? 2
        let side = room > column ? ((room - column) / 2 * scale).rounded(.down) / scale : 0
        let edges = NSEdgeInsets(top: floating.safeTop + floating.top + 8, left: side, bottom: floating.bottom + 8,
                                 right: room > column ? room - column - side + shift : shift)
        if !NSEdgeInsetsEqual(edges, contentInsets) {
            applying = true
            contentInsets = edges
            // The scroller runs the panel's whole height (the content insets would shorten it to the space between the
            // floating cards and the composer), clear of the panel's rounded corners.
            let corner = theme.radius.panel / 2
            scrollerInsets = NSEdgeInsets(top: corner - edges.top, left: 0, bottom: corner - edges.bottom, right: -edges.right)
            applying = false
        }
        super.tile()
    }
}

/// What the transcript's action bars ask the app to do (ADR 0059).
struct TranscriptIntents {
    /// A fork keeping the conversation up to a line (nil: none of it, a new Session in the same folder), with
    /// an optional draft and its images for the composer.
    var fork: (_ at: String?, _ draft: String?, _ images: [ShownImage]) -> Void = { _, _, _ in }
    /// Rewind to before a prompt (asks first).
    var rewind: (TranscriptRow) -> Void = { _ in }
    /// Send an edited prompt: rewind to before it, then send the new text with its images.
    var sendEdit: (TranscriptRow, String) -> Void = { _, _ in }
    /// Rewind and Edit need the Session idle and headless.
    var canRewind = false
    /// `!` commands (ADR 0068).
    var stopShell: (UUID) -> Void = { _ in }
    var removeShell: (UUID) -> Void = { _ in }
    var rerunShell: (UUID) -> Void = { _ in }
    var rerunShellCommand: (String) -> Void = { _ in }
    var askShell: (UUID) -> Void = { _ in }
    /// Proposed plans (ADR 0072).
    var openPlan: () -> Void = {}
    var planComments: (String) -> Int = { _ in 0 }
    var decidePlan: (PlanDecision, ToolPermissionRequest) -> Void = { _, _ in }
    /// Side chat markers open their side chat (ADR 0074).
    var openSideChat: (SessionID) -> Void = { _ in }
    /// A fork's "Forked from" line opens the parent (ADR 0176).
    var openForkParent: (SessionID) -> Void = { _ in }
    /// A reply's right-click menu (ADR 0110); nil leaves the item out.
    var quote: ((String) -> Void)? = nil
    var askInSideChat: ((String) -> Void)? = nil
    /// A link in a reply to a file in the Session's folder opens it (ADR 0141); false: the system opens it.
    var openLink: (URL) -> Bool = { _ in false }
    var linkedFile: (URL) -> String? = { _ in nil }
    var fileAction: (String, FileMentionAction) -> Void = { _, _ in }
}

/// A reusable table cell hosting one SwiftUI row view.
final class HostingCell: NSTableCellView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        // While a row's height animates (a tool run expanding), its content is taller than the cell: clipped, it
        // is revealed as the row grows instead of drawing over the rows below.
        clipsToBounds = true
        // The table gives the row its height (`heightOfRow`) and the host fills the cell by its frame: no constraints
        // and no intrinsic size, which SwiftUI otherwise recomputed (and Auto Layout re-solved) for every visible row
        // on every frame of a resize.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    /// Flipped, so the content hangs from the cell's top while its height animates. Unflipped, it hung from the
    /// bottom: an expanding row's header slid in from above the clip instead of staying put.
    override var isFlipped: Bool { true }

    /// Top-aligned: SwiftUI centers content that doesn't fit its frame, so while a row's height animated the row
    /// jumped (up when it expanded, down when it collapsed) and slid back as the spring settled.
    func set<V: View>(_ view: V) { host.rootView = AnyView(view.frame(maxHeight: .infinity, alignment: .top)) }
}


/// Asks before a rewind (ADR 0059), and while one waits for its prompt, says so at the end of the transcript
/// with Undo.
struct RewindConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .confirmationDialog("Rewind to before this message?", isPresented: Binding(
                get: { model.rewindRequest != nil }, set: { if !$0 { model.rewindRequest = nil } }),
                titleVisibility: .visible, presenting: model.rewindRequest) { r in
                if r.canRestoreCode {
                    Button("Rewind Conversation and Code") { Task { await model.confirmRewind(r, restoreCode: true) } }
                }
                Button("Rewind Conversation") { Task { await model.confirmRewind(r, restoreCode: false) } }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                Text(r.canRestoreCode
                     ? "The conversation after it is set aside and the message goes back into the text box. “Code” also undoes the file changes Claude made since."
                     : "The conversation after it is set aside and the message goes back into the text box. Files stay as they are: this Session saved no checkpoint for that message.")
            }
            .overlay(alignment: .bottom) {
                if let id = model.selectedSessionID, model.pendingRewinds[id] != nil {
                    HStack(spacing: theme.spacing.m) {
                        Label("Rewound. Your next message continues from here.", systemImage: "arrow.counterclockwise")
                            .font(.ui(.callout))
                        Button("Undo") { model.undoRewind(id) }.buttonStyle(.wash)
                    }
                    .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s).padding(.vertical, theme.spacing.s)
                    .raisedPanel(theme)
                    .padding(.bottom, insets.bottom + theme.spacing.m)
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Undo rewind") { model.undoRewind(id) }
                }
            }
    }
}


/// A debug trace of the transcript's scroll position (`-scrollTracePath FILE`): one line per table update and per
/// scroll, to find jumps by numbers (where the end is, where the last prompt sits on screen) instead of by eye.
enum ScrollTrace {
    nonisolated(unsafe) private static let handle: FileHandle? = {
        guard let path = UserDefaults.standard.string(forKey: "scrollTracePath") else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = FileHandle(forWritingAtPath: path)
        handle?.seekToEndOfFile()
        return handle
    }()
    private static let start = Date()

    static var isOn: Bool { handle != nil }

    static func write(event: String, rows: Int, tail: [String], docHeight: CGFloat, clipY: CGFloat, gapBelowEnd: CGFloat,
                      lastPrompt: Int?, lastPromptY: CGFloat?, top: Int, topY: CGFloat) {
        guard let handle else { return }
        let t = Date().timeIntervalSince(start)
        let line = String(format: "%.3f %@ rows=%d tail=%@ doc=%.1f clipY=%.1f gap=%.1f prompt=%d promptY=%@ top=%d topY=%.1f\n", t, event, rows,
                          tail.joined(separator: ","), docHeight, clipY, gapBelowEnd, lastPrompt ?? -1,
                          lastPromptY.map { String(format: "%.1f", $0) } ?? "-", top, topY)
        handle.write(Data(line.utf8))
    }
}

/// A debug log of frame timing (`-frameLogPath FILE`): one line per second with the frames the transcript's display
/// link got, how many vsyncs were missed (the main thread was busy past a frame's deadline: what shows as a stutter
/// while scrolling) and the longest gap. Measured inside the app, so it needs no system-wide tracing.
@MainActor
final class FrameLog: NSObject {
    private let handle: FileHandle
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0, secondStart: CFTimeInterval = 0
    private var frames = 0, missed = 0, longest: CFTimeInterval = 0

    init?(view: NSView) {
        guard let path = UserDefaults.standard.string(forKey: "frameLogPath") else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: path) else { return nil }
        self.handle = handle
        self.view = view
        super.init()
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard view?.window != nil || last == 0 else { link.invalidate(); return }
        let now = link.timestamp, frame = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        if last > 0 {
            let gap = now - last
            frames += 1
            missed += max(Int((gap / frame).rounded()) - 1, 0)
            longest = max(longest, gap)
        } else {
            secondStart = now
        }
        last = now
        guard now - secondStart >= 1 else { return }
        let line = String(format: "wall=%.3f frames=%d missed=%d longest_ms=%.1f hz=%.0f\n",
                          Date().timeIntervalSince1970, frames, missed, longest * 1000, 1 / frame)
        handle.write(Data(line.utf8))
        secondStart = now; frames = 0; missed = 0; longest = 0
    }
}

/// A new Session before its first prompt (ADR 0103): a quiet question over the empty transcript, with the folder and
/// branch it will work in, picked here and nowhere else (ADR 0185).
private struct NewSessionHero: View {
    let id: SessionID
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.spacing.s) {
            Spacer(minLength: 0).frame(maxHeight: 220)  // raw: the design's hero offset, less in a short window
            Text("What are we working on?")
                .font(.ui(size: theme.type.title + 5, weight: .semibold)).tracking(-0.3)  // raw: the design's 22 pt
                .foregroundStyle(.primary)
                .allowsHitTesting(false)
            HStack(spacing: theme.spacing.xs) {
                FolderChip(id: id)
                if model.drafts[id]?.repo != nil { BranchChip(id: id) }
            }
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.center)
        .padding(.top, insets.top).padding(.bottom, insets.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .readableColumn(theme)  // centered over the composer, beside the environment card
    }
}
