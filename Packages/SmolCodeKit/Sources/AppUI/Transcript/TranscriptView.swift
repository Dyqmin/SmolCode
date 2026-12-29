import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// The transcript component: `NSTableView` with cell reuse, rows rendered by SwiftUI inside reused hosting
/// cells (principles.md, "Native feel"). Only visible rows are decoded.
struct TranscriptView: View {
    var body: some View { TranscriptContent() }
}

private struct LiveTurn: Equatable { var transcript: ObjectIdentifier, live: Bool }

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
                            onSendPrompt: { model.composer.prefill = $0 },
                            onAnswer: { text in Task { await model.send(text, to: transcript.sessionID) } }) { offset in
                // A fork's preview shows its parent's file: its offsets aren't the fork's (ADR 0176).
                if transcript.preview == nil { model.markSeen(transcript.sessionID, upTo: offset) }
            }
            // By the model: the table stays from one transcript to the next, and a draft's is replaced when its folder is fixed.
            .onChange(of: ObjectIdentifier(transcript), initial: true) { runtime?.reconcile(with: transcript.rows) }
            // A running turn shows its Task list and its running step (ADR 0105), wherever it runs.
            .onChange(of: LiveTurn(transcript: ObjectIdentifier(transcript), live: model.attention.isTurnLive(transcript.sessionID)), initial: true) { _, turn in
                transcript.turnLive = turn.live
            }
            .onChange(of: transcript.editText) { transcript.editingHeightChanged += 1 }
            .modifier(RewindConfirmation())
            .overlay {
                if transcript.rows.isEmpty, runtime?.pendingPrompt == nil, model.prompts.starting[transcript.sessionID] == nil,
                   model.drafts[transcript.sessionID] != nil {
                    NewSessionHero(id: transcript.sessionID).id(transcript.sessionID)  // another folder keeps it, so its menu can close
                }
            }
            // Runs under the floating composer and banners (the scroll view insets its content), never under the
            // Session's bar: ignoring the safe area here would extend it up to the window's top edge.
        } else if model.workspaces.sidebar.workspaces.isEmpty {
            // The first launch: the one step that fills the sidebar.
            ContentUnavailableView {
                Label("Create your first Workspace", systemImage: "square.stack.3d.up")
            } description: {
                Text("Group your repos into a Workspace to sort Sessions automatically.")
            } actions: {
                Button("New Workspace…") { model.workspaces.editor = .create }.buttonStyle(.washProminent)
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
            fork: { at, draft, images in Task { await model.forks.fork(forkSource, at: at, draft: draft, images: images) } },
            rewind: { row in model.rewinds.ask(id, before: row) },
            sendEdit: { row, text in Task { await model.rewinds.edit(id, prompt: row, text: text) } },
            canRewind: model.rewinds.canRewind(id),
            startEdit: { model.rewinds.startEdit(id, prompt: $0, open: $1) },
            stopShell: { model.shellCommands.stop($0) },
            removeShell: { model.shellCommands.remove($0) },
            rerunShell: { model.shellCommands.rerun($0, in: model.shellFolder) },
            rerunShellCommand: { command in
                if let id = model.selectedSessionID { model.shellCommands.rerun(command: command, for: id, in: model.shellFolder(id)) }
            },
            askShell: { command in Task { await model.askAboutShell(command, in: id) } },
            agentName: model.agentName(model.selectedSessionID),
            openPlan: { model.plans.show() },
            planChoices: model.plans.choices(in: id),
            planComments: { model.plans.comments(on: $0, in: id).count },
            answerPlan: { answer, plan in Task { await model.plans.answer(answer, to: plan, in: id) } },
            openSideChat: { model.sideChats.show($0) },
            openForkParent: { model.openForkParent($0) },
            app: model,
            quote: { text in if let id = model.selectedSessionID { model.composer.quote(text, for: id) } },
            askInSideChat: { model.sideChats.askAbout($0) },
            openLink: { model.openLinkedFile($0) },
            linkedFile: { model.linkedFile($0)?.path },
            fileAction: { model.perform($1, onMention: $0) })
    }

    /// Side chats under the row they branched after (ADR 0074): the last row starting at or before the branch
    /// point. The open one is marked. A fork's "Forked from" line under the last row it copied (ADR 0176).
    func markers(_ t: TranscriptModel) -> RowMarkers {
        guard t.sessionID == model.selectedSessionID else { return RowMarkers() }
        var byRow: [ByteOffset: [SideChatItem]] = [:]
        for item in model.sideChats.items {
            guard let anchor = item.anchor, let row = t.rows.last(where: { $0.firstOffset <= anchor }) else { continue }
            byRow[row.id, default: []].append(item)
        }
        let parent = model.nested.parents[t.sessionID.rawValue].map(SessionID.init)
        // A nested Session's brief says where it came from.
        let fork = parent != nil ? nil : t.forkPoint.flatMap { row in t.forkParent.map { ForkMarker(row: row, parent: $0, title: t.forkParentTitle) } }
        var nested: [ByteOffset: NestedCard] = [:]
        for call in t.nestedCalls {
            // The calls a nested fork copied are its parent's: no live cards here, and no row of itself (ADR 0211).
            guard parent == nil, let r = model.nested.record(toolUse: call.toolUse) else { continue }
            nested[call.row] = NestedCard(r, toolUse: call.toolUse, offerOpen: model.nested.openOffers.contains(r.id),
                                          parentWorks: r.state == .open && model.attention.isTurnLive(t.sessionID))
        }
        // The brief is a nested Session's first row, or a nested fork's first own one.
        let started = parent.flatMap { parent in
            (model.nested.record(child: t.sessionID)?.fork == true ? t.briefRow() : t.rows.first?.id)
                .map { ForkMarker(row: $0, parent: parent, title: model.title(of: parent)) }
        }
        var outcomes: [ByteOffset: [GoalOutcome]] = [:]
        for outcome in model.goals.outcomes(of: t.sessionID) {
            guard let row = t.rows.last(where: { UInt64($0.firstOffset) < outcome.anchor }) else { continue }
            outcomes[row.id, default: []].append(outcome)
        }
        return RowMarkers(goals: outcomes, sideChats: byRow, open: model.sideChats.isPanelOpen ? model.sideChats.openID : nil, fork: fork,
                          nested: nested, startedFrom: started)
    }

    func tail(_ runtime: SessionRuntime?) -> [TailRow] {
        let starting = (model.selectedSessionID.flatMap { model.prompts.starting[$0] } ?? []).enumerated().map { i, p in
            TailRow.prompt(p.text, images: p.images, waiting: -i)  // sent ones count up from 1
        }
        guard let runtime else { return starting + shell }
        let openRun = { if case .toolRun? = model.transcript?.rows.last { true } else { false } }()
        // Approvals sit above the composer, not in the transcript (ADR 0092): answering doesn't move the text.
        return model.nestedWork.withOpenOffer(runtime.liveRows(openRun: openRun, starting: starting), of: model.transcript) + shell
    }

    /// `!` commands waiting for the next prompt (ADR 0068).
    var shell: [TailRow] {
        model.shellCommands.commands(of: model.selectedSessionID).map { TailRow.shell($0.snapshot) }
    }
}

/// A new Session before its first prompt (ADR 0103): a quiet question over the empty transcript, over the
/// environment card, where its folder and branch are picked (ADRs 0185, 0199).
private struct NewSessionHero: View {
    let id: SessionID
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme
    @State private var menu: DraftMenuKind?

    var body: some View {
        VStack(spacing: theme.spacing.l) {
            Spacer(minLength: 0)
            Text("What are we working on?")
                .font(.ui(size: theme.type.title + 5, weight: .semibold)).tracking(-0.3)  // raw: the design's 22 pt
                .foregroundStyle(.primary)
                .allowsHitTesting(false)
            EnvironmentCardContent(id: id, menu: $menu)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.center)
        .padding(.top, insets.top).padding(.bottom, insets.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(DraftMenus(id: id, menu: $menu, bottom: insets.bottom))
        .readableColumn(theme)  // centered over the composer
    }
}
