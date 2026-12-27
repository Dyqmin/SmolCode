import AppCore
import Layouts
import ReadModel
import SwiftUI

/// The side chat symbol, shared by the panel, its tabs and the transcript markers.
enum SideChatSymbol {
    static let name = "text.bubble"
}

/// Under the row a side chat branched after (ADR 0074): a hairline and a quiet caption per side chat, in
/// secondary text, no card and no color. The one open in the panel is a shade stronger. Clicking opens it.
struct SideChatMarkerView: View {
    let items: [SideChatItem]
    let open: SessionID?
    let action: (SessionID) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        // One rule through the first caption; more side chats from the same spot stack under it, centered.
        VStack(spacing: theme.spacing.xs) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: theme.spacing.m) {
                    if index == 0 { rule }
                    caption(item).layoutPriority(1)
                    if index == 0 { rule }
                }
            }
        }
        .padding(.vertical, theme.spacing.s)
    }

    private func caption(_ item: SideChatItem) -> some View {
        Button { action(item.id) } label: {
            Label {
                Text("Side chat · ").foregroundStyle(.textTertiary) + Text(item.question)
            } icon: {
                Image(systemName: SideChatSymbol.name)
            }
            .font(.ui(.caption))
            .foregroundStyle(item.id == open ? .textPrimary : .textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            // A small pill between the rules, like a tool run (ADR 0096).
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(item.id == open ? 0.08 : 0.045)))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help(item.question)
        .accessibilityLabel("Side chat: \(item.question)")
        .accessibilityHint("Opens it in the side chat panel")
    }

    private var rule: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).frame(minWidth: 24, maxWidth: .infinity)
    }
}

/// The side pane's side chat (ADRs 0074, 0194): the conversation of the one whose tab shows, and a field to ask. One view
/// for all of a Session's side chat tabs.
struct SideChatPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            SideChatContent().frame(maxHeight: .infinity)
            SideChatField()
        }
        // The transcript is read while the tab exists, however it was opened or closed.
        .onAppear { model.sideChats.loadTranscript() }
        .onDisappear { model.sideChats.panelClosed() }
    }
}

/// The open side chat's own conversation, or what a new one is.
private struct SideChatContent: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.sideChats.openID != nil, let t = model.sideChats.transcript {
            let runtime = model.runtime(for: t.sessionID)
            TranscriptTable(transcript: t, generation: t.generation, editingHeight: t.editingHeightChanged,
                            tail: tail(runtime), runtime: runtime, theme: theme,
                            reduceMotion: model.motion.reduceMotion,
                            onOpenChange: { model.showChanges(focus: $0) },
                            intents: TranscriptIntents(agentName: model.agentName(t.sessionID), quote: { model.sideChats.quote($0) }), onSendPrompt: { _ in }, onSeenEnd: { _ in })
                .environment(\.floatingInsets, FloatingInsets())  // nothing floats over the side chat's transcript
                .id(ObjectIdentifier(t))
                .overlay {
                    if t.rows.isEmpty, runtime?.pendingPrompt == nil { ProgressView().controlSize(.small) }
                }
        } else {
            VStack(spacing: theme.spacing.m) {
                Image(systemName: SideChatSymbol.name).font(.ui(.title2)).foregroundStyle(.textSecondary)
                Text("Ask on the side").font(.ui(.headline))
                Text("A side chat is a fork of this Session: it knows the conversation so far and can use tools, "
                     + "and nothing in it changes the Session. It's marked in the transcript where you asked.")
                    .font(.ui(.callout)).foregroundStyle(.textSecondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Text("Asks about “\(model.selectedSessionName ?? "this Session")” · the Session keeps going")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textSecondary).multilineTextAlignment(.center)
                    .lineLimit(2).frame(maxWidth: 300)
            }
            .padding(theme.spacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The prompt being sent (without its side chat reminder), replies streaming in, approvals.
    private func tail(_ runtime: SessionRuntime?) -> [TailRow] {
        guard let runtime else { return [] }
        let openRun = { if case .toolRun? = model.sideChats.transcript?.rows.last { true } else { false } }()
        return runtime.liveRows(openRun: openRun, display: SideChatMarker.display)
            + (runtime.pendingRequests + [runtime.question].compactMap(\.self)).map(TailRow.request)
    }
}

/// "Ask on the side…" for a new side chat, "Follow up…" in an open one (a `MessageField`); while a reply is
/// coming, its button stops it.
private struct SideChatField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.spacing.s) {
            // A quote from Ask in Side Chat or Quote waits here for the question (ADR 0110).
            if let quote = model.sideChats.waitingQuote {
                QuoteChip(text: quote) { model.sideChats.removeQuote() }
            }
            MessageField(placeholder: model.sideChats.openID == nil ? "Ask on the side…" : "Follow up…",
                         enabled: model.sideChats.openID != nil || model.sideChats.canStart,
                         busy: model.runtime(for: model.sideChats.openID)?.isTurnActive == true,
                         onStop: { if let id = model.sideChats.openID { Task { await model.sideChats.interrupt(id) } } },
                         focusOnAppear: !model.toggles.sidePane.restored,
                         focusKey: FocusKey(chat: model.sideChats.openID, open: model.sideChats.isPanelOpen,
                                            request: model.sideChats.focusRequest),
                         draft: draft) { q in
                guard let field = model.sideChats.field else { return }
                Task { await model.sideChats.ask(q, from: field) }
            }
            .messageFieldSurface(theme)
        }
        .padding(theme.spacing.m)
    }

    private var draft: Binding<String>? {
        guard let field = model.sideChats.field else { return nil }
        return Binding { [model] in model.sideChats.draft(for: field) } set: { [model] in model.sideChats.setDraft($0, for: field) }
    }

    private struct FocusKey: Hashable {
        var chat: SessionID?
        var open: Bool
        var request: Int
    }
}
