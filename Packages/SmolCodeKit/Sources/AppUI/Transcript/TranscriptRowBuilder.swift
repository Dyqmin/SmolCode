import AppCore
import AppKit
import Layouts
import ReadModel
import Runners
import SwiftUI

/// Builds the views of the transcript's rows and of the tail rows below them, with what they do. The table's cells and the
/// sizers that measure rows both show these, so a row is as tall as it was measured.
@MainActor
final class TranscriptRowBuilder {
    var transcript: TranscriptModel
    let hover = HoverState()
    var theme = Theme.default
    var intents = TranscriptIntents()
    var markers = RowMarkers()
    weak var runtime: SessionRuntime?
    var onOpenChange: (String) -> Void = { _ in }
    var onSendPrompt: (String) -> Void = { _ in }
    var onAnswer: ((String) -> Void)?
    /// Changes what a row shows, and its height with it: with the spring when the flag says so.
    var toggle: (TranscriptRow, _ animated: Bool, _ change: (TranscriptModel) -> Void) -> Void = { _, _, _ in }
    /// An HTML visual reported its content height.
    var visualHeightChanged: (TranscriptRow, CGFloat) -> Void = { _, _ in }

    init(transcript: TranscriptModel) { self.transcript = transcript }

    /// The kinds of row that share their views: one sizer each, and one pool of cells (`viewFor`).
    enum RowKind: String {
        case prompt, reply, tool
        /// Everything rare. Cells don't keep these rows' views: a visual's web view and the height it reports, an
        /// unanswered question's or a next step card's fields.
        case other
        /// The rows below the transcript's (`TailRow`).
        case tail

        var cell: NSUserInterfaceItemIdentifier { .init("TranscriptCell." + rawValue) }
    }

    func kind(of r: TranscriptRow) -> RowKind {
        switch transcript.content(for: r) {
        case .prompt: .prompt
        case .assistant: .reply
        case .toolRun: .tool
        default: .other
        }
    }

    /// While a reply streams in, the transcript's last row doesn't show the reply bar: the streaming reply
    /// keeps that room, and the row that replaces it gets the bar (no jump when it lands).
    var tailHasMessage = false
    func hidesBar(_ r: TranscriptRow) -> Bool { tailHasMessage && transcript.rows.last?.id == r.id }

    /// A row's view in its cell. A cell keeps its views from one prompt, reply or step group to the next (the reply's
    /// text view with its TextKit stack above all), so what they remember of a row is tied to the row
    /// (`transcriptRow`, `RowHover`, `ownedByRow`, `startRow`). The other kinds are made again for each row.
    func rowView(_ r: TranscriptRow) -> AnyView {
        kind(of: r) == .other ? AnyView(rowContent(r).id(shown(r))) : AnyView(rowContent(r))
    }

    /// A row's view without its identity: the sizer measures one row after another in one view graph, updated
    /// in place (by the row's identity, every measure built a whole new graph: ~2 ms for a prompt).
    func rowContent(_ r: TranscriptRow) -> some View {
        transcriptRow(r)
            .readableColumn(theme, trailing: 0)
            .environment(\.replyTextRow, replyRowKey(r))
            .environment(\.transcriptRow, shown(r))
            .environment(\.replyQuoteActions, ReplyQuoteActions(quote: intents.quote, askInSideChat: intents.askInSideChat,
                                                                openLink: intents.openLink, linkedFile: intents.linkedFile,
                                                                fileAction: intents.fileAction,
                                                                runShell: intents.rerunShellCommand))
    }

    /// Does something with a row of `t`, unless the table shows another transcript by now. What a row's view does can come late (an
    /// edit waits for the harness's answer, a visual reports its height), and the other one has rows at the same offsets.
    private func with(_ t: TranscriptModel, _ act: (TranscriptRowBuilder) -> Void) {
        if t === transcript { act(self) }
    }

    func transcriptRow(_ r: TranscriptRow) -> TranscriptRowView {
        let t = transcript
        return TranscriptRowView(row: r, content: transcript.content(for: r), expanded: transcript.expanded.contains(r.id),
                          openSteps: transcript.toggledSteps[r.id] ?? [],
                          toggle: { [weak self] in self?.with(t) { $0.toggle(r, true) { $0.toggle(r) } } },
                          toggleStep: { [weak self] i in self?.with(t) { $0.toggle(r, true) { $0.toggleStep(r, i) } } },
                          openChange: { [weak self] path in self?.onOpenChange(path) },
                          actions: actions(for: r),
                          editing: transcript.editing == r.id ? Binding(get: { [transcript] in transcript.editText },
                                                                        set: { [transcript] in transcript.editText = $0 }) : nil,
                          hover: hover,
                          visualHeight: transcript.visualHeights[r.id],
                          onVisualHeight: { [weak self] h in self?.with(t) { $0.visualHeightChanged(r, h) } },
                          sendPrompt: { [weak self] text in self?.with(t) { $0.onSendPrompt(text) } },
                          answer: onAnswer.map { send in { send($0) } },
                          dismiss: { [transcript] in transcript.dismissNextStep() },
                          rerunShell: { [intents] command in intents.rerunShellCommand(command) },
                          goals: markers.goals[r.id] ?? [],
                          sideChats: markers.sideChats[r.id] ?? [], openSideChatID: markers.open,
                          openSideChat: { [intents] in intents.openSideChat($0) },
                          forkedFrom: markers.forkMarker(under: r.id),
                          openForkParent: { [intents] in intents.openForkParent($0) },
                          runningStep: transcript.runningStep(of: r),
                          working: transcript.turnLive && !transcript.promptSent && transcript.rows.last?.id == r.id && !tailHasMessage,
                          turnChanges: transcript.turnChanges(for: r),
                          isPastNextStep: transcript.promptSent || transcript.rows.last?.id != r.id,
                          nested: markers.nested[r.id], app: intents.app,
                          startedFrom: markers.startedFrom?.row == r.id ? markers.startedFrom : nil)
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
                kind: .prompt, timestamp: { t.timestamp(of: r) },
                copy: { Self.copy(text()) },
                fork: { [intents] in intents.fork(t.anchor(before: index), text(), t.promptImages(of: r)) },
                rewind: canRewind ? { [intents] in intents.rewind(r) } : nil,
                edit: canRewind ? { [weak self, intents] in
                    intents.startEdit(r) {
                        self?.with(t) {
                            t.editText = text()
                            $0.toggle(r, false) { $0.editing = r.id }
                        }
                    }
                } : nil,
                cancelEdit: { [weak self] in self?.with(t) { $0.toggle(r, false) { $0.editing = nil } } },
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
            timestamp: { t.timestamp(of: r) },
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

    /// Not by the Session: its file can hold another conversation with a row at the same place (`contentID`).
    func replyRowKey(_ r: TranscriptRow) -> String { "\(transcript.contentID)|\(r.id)|\(r.offsets.count)" }

    private func shown(_ r: TranscriptRow) -> ShownRow { ShownRow(content: transcript.contentID, row: r.id) }

    /// A tail row in its cell, made again for each row: Sessions' tail rows can have the same IDs.
    func tailCell(_ row: TailRow) -> some View { tailView(row).id(row.id).id(transcript.contentID) }

    func tailView(_ row: TailRow) -> AnyView {
        AnyView(tailContent(row).readableColumn(theme, trailing: 0))
    }

    private func tailContent(_ row: TailRow) -> AnyView {
        switch row {
        case .prompt(let text, let images, _):
            // With the room of the prompt's hover bar (hidden), like the row that replaces it: no jump.
            AnyView(TranscriptRowView(row: .prompt(uuid: nil, offset: 0), content: .prompt(text: text, timestamp: nil, images: images),
                                      expanded: false, openSteps: [], toggle: {}, toggleStep: { _ in },
                                      actions: RowActions(kind: .prompt, timestamp: { nil }, copy: {}, fork: {}, placeholder: true)))
        case .message(let m):
            AnyView(InFlightRowView(message: m))
        case .offer(let card):
            AnyView(NestedSessionRow(card: card, title: card.record.title, model: intents.app).padding(.vertical, theme.spacing.s))
        case .shell(let s):
            AnyView(ShellRunView(run: s.run, running: s.running, note: s.note, attached: s.canRun,
                                 onStop: s.running ? { [weak self] in self?.intents.stopShell(s.id) } : nil,
                                 onRemove: { [weak self] in self?.intents.removeShell(s.id) },
                                 startedAt: s.startedAt, duration: s.duration,
                                 onRerun: s.canRun ? { [weak self] in self?.intents.rerunShell(s.id) } : nil,
                                 onAsk: s.canRun ? { [weak self] in self?.intents.askShell(s.id) } : nil, agent: intents.agentName)
                .padding(.vertical, theme.spacing.s))
        case .request(let r) where r.plan != nil:
            AnyView(ProposedPlanCard(plan: r.plan!, agent: intents.agentName, choices: intents.planChoices, actions: PlanCardActions(
                open: { [weak self] in self?.intents.openPlan() },
                commentCount: { [weak self] in self?.intents.planComments(r.plan!) ?? 0 },
                answer: { [weak self] in self?.intents.answerPlan($0, r.plan!) })))
        case .request(let r):
            AnyView(ApprovalCardView(request: r, agent: intents.agentName, reason: reason(for: r), respond: { [weak self] decision in
                guard let self, let rt = self.runtime else { return }
                let app = self.intents.app
                Task { if let app { await app.prompts.respond(r, decision, in: rt) } else { await rt.respond(r, decision) } }
            }))
        }
    }

    /// The agent's reason: the text streamed just before the request, else Bash's description.
    private func reason(for r: ToolPermissionRequest) -> String? {
        runtime?.inFlight.last(where: { !$0.text.isEmpty })?.text ?? r.description
    }
}
