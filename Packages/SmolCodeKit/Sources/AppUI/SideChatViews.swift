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
                Text("Side chat · ").foregroundStyle(.tertiary) + Text(item.question)
            } icon: {
                Image(systemName: SideChatSymbol.name)
            }
            .font(.ui(.caption))
            .foregroundStyle(item.id == open ? .primary : .secondary)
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

/// The side chat panel (component `sideChat`, ADR 0074): beside the Session, with a tab per side chat, the
/// open side chat's conversation and a field to ask. Hidden (no width) while closed.
struct SideChatPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage("sideChatWidth") private var width: Double = 420
    @State private var dragStart: Double?

    var body: some View {
        if model.sideChatPanelOpen, model.selectedSessionID != nil {
            // Its own content panel beside the Session's (ADR 0090); the gap between them is the resize handle.
            ContentPanel {
                VStack(spacing: 0) {
                    SideChatHeader()
                    SideChatContent().frame(maxHeight: .infinity)
                    SideChatField()
                }
            }
            .frame(width: width)
            .overlay(alignment: .leading) { handle.offset(x: -theme.spacing.m / 2 - 4) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Side chat")
        }
    }

    /// The gap at the leading edge: drag it to resize (300–720 pt, remembered).
    private var handle: some View {
        Color.clear.frame(width: 8)
            .overlay {
                Color.clear.frame(width: 8).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            let start = dragStart ?? width
                            dragStart = start
                            width = min(max(start - g.translation.width, 300), 720)
                        }
                        .onEnded { _ in dragStart = nil })
            }
            .accessibilityHidden(true)
    }
}

/// Tabs (one per side chat), + for a new one, and close.
private struct SideChatHeader: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            // Title and what it asks about (ADR 0096), then the tabs.
            HStack(spacing: theme.spacing.s) {
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    HStack(spacing: theme.spacing.s + theme.spacing.xxs) {
                        Text("Side chat").font(.ui(size: theme.type.title - 1, weight: .semibold))
                        Text("/btw").font(.ui(size: theme.type.uiCaption, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, theme.spacing.s + theme.spacing.xxs).padding(.vertical, theme.spacing.xxs + 1)
                            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.05)))
                    }
                    Text("Asks about “\(model.selectedSession?.displayName ?? "this Session")” · the Session keeps going")
                        .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: theme.spacing.s)
                Button { model.newSideChat() } label: { Label("New side chat", systemImage: "plus") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .disabled(!model.canStartSideChat).help("New side chat")
                Button { model.closeSideChatPanel() } label: { Label("Close side chat panel", systemImage: "xmark") }
                    .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                    .help("Close the side chat panel (⌘;)")
            }
            if model.selectedSideChats.count > 1 || (model.openSideChat == nil && !model.selectedSideChats.isEmpty) {
                tabs
            }
        }
        .padding(.leading, theme.spacing.xl).padding(.trailing, theme.spacing.m)
        .padding(.top, theme.spacing.ml).padding(.bottom, theme.spacing.m)
    }

    private var tabs: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: theme.spacing.xs) {
                    ForEach(model.selectedSideChats) { item in
                        tab(item)
                    }
                    if model.openSideChat == nil {
                        Label("New side chat", systemImage: SideChatSymbol.name)
                            .font(.ui(.callout)).lineLimit(1)
                            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
                    }
                }
            }
    }

    private func tab(_ item: SideChatItem) -> some View {
        let selected = model.openSideChat == item.id
        return Button { model.showSideChat(item.id) } label: {
            Label(item.question, systemImage: SideChatSymbol.name)
                .font(.ui(.callout)).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)
                .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                .foregroundStyle(selected ? .primary : .secondary)
                .background(Capsule(style: .continuous).fill(Color.primary.opacity(selected ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.question)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The open side chat's own conversation, or what a new one is.
private struct SideChatContent: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.openSideChat != nil, let t = model.sideTranscript {
            let runtime = model.runtime(for: t.sessionID)
            TranscriptTable(transcript: t, generation: t.generation, editingHeight: t.editingHeightChanged,
                            tail: tail(runtime), runtime: runtime, theme: .default,
                            reduceMotion: model.motion.reduceMotion, insets: FloatingInsets(),
                            onOpenChange: { model.showChanges(focus: $0) },
                            intents: TranscriptIntents(quote: { model.quoteInSideChat($0) }), onSendPrompt: { _ in }, onSeenEnd: { _ in })
                .id(ObjectIdentifier(t))
                .overlay {
                    if t.rows.isEmpty, runtime?.pendingPrompt == nil { ProgressView().controlSize(.small) }
                }
        } else {
            VStack(spacing: theme.spacing.m) {
                Image(systemName: SideChatSymbol.name).font(.ui(.title2)).foregroundStyle(.secondary)
                Text("Ask on the side").font(.ui(.headline))
                Text("A side chat is a fork of this Session: it knows the conversation so far and can use tools, "
                     + "and nothing in it changes the Session. It's marked in the transcript where you asked.")
                    .font(.ui(.callout)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            .padding(theme.spacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The prompt being sent (without its side chat reminder), replies streaming in, approvals.
    private func tail(_ runtime: SessionRuntime?) -> [TailRow] {
        guard let runtime else { return [] }
        var rows: [TailRow] = []
        if let p = runtime.pendingPrompt { rows.append(.prompt(SideChatMarker.display(p))) }
        // After a tool run, thinking and tool calls join it (InFlightMessage.joinsOpenRun).
        let openRun = { if case .toolRun? = model.sideTranscript?.rows.last { true } else { false } }()
        rows += runtime.inFlight.compactMap { m -> TailRow? in
            var m = m
            m.joinsOpenRun = openRun
            return m.isEmpty ? nil : .message(m)
        }
        rows += runtime.pendingRequests.map(TailRow.request)
        return rows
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
            if let quote = model.pendingSideChatQuote {
                QuoteChip(text: quote) { model.removeSideChatQuote() }
            }
            MessageField(placeholder: model.openSideChat == nil ? "Ask on the side…" : "Follow up…",
                         enabled: model.openSideChat != nil || model.canStartSideChat,
                         busy: model.runtime(for: model.openSideChat)?.isTurnActive == true,
                         onStop: { Task { await model.interruptSideChat() } },
                         focusKey: FocusKey(chat: model.openSideChat, open: model.sideChatPanelOpen,
                                            request: model.sideChatFocusRequest)) { q in
                Task { await model.askSideChat(q) }
            }
            .messageFieldSurface(theme)
        }
        .padding(theme.spacing.m)
    }

    private struct FocusKey: Hashable {
        var chat: SessionID?
        var open: Bool
        var request: Int
    }
}
