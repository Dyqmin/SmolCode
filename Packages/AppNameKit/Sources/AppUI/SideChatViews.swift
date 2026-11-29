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
        VStack(spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 10) {
                    if index == 0 { rule }
                    caption(item).layoutPriority(1)
                    if index == 0 { rule }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func caption(_ item: SideChatItem) -> some View {
        Button { action(item.id) } label: {
            Label {
                Text("Side chat · ").foregroundStyle(.tertiary) + Text(item.question)
            } icon: {
                Image(systemName: SideChatSymbol.name)
            }
            .font(.caption)
            .foregroundStyle(item.id == open ? .primary : .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .contentShape(Rectangle())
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
            HStack(spacing: 0) {
                handle
                VStack(spacing: 0) {
                    SideChatHeader()
                    Divider().opacity(0.5)
                    SideChatContent().frame(maxHeight: .infinity)
                    SideChatField()
                }
            }
            .frame(width: width)
            .background(background)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Side chat")
        }
    }

    private var background: Color {
        theme.surface == .ink ? theme.palette.color(\.window) : Color(nsColor: .windowBackgroundColor)
    }

    /// The leading edge: a hairline you can drag to resize (300–720 pt, remembered).
    private var handle: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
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
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.selectedSideChats) { item in
                        tab(item)
                    }
                    if model.openSideChat == nil {
                        Label("New side chat", systemImage: SideChatSymbol.name)
                            .font(.callout).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .wash(radius: 7, opacity: 0.08)
                    }
                }
            }
            Button { model.newSideChat() } label: { Image(systemName: "plus") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("New side chat").accessibilityLabel("New side chat")
                .disabled(!model.canStartSideChat)
            Button { model.closeSideChatPanel() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Close the side chat panel (⌘;)").accessibilityLabel("Close side chat panel")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(height: 44)
    }

    private func tab(_ item: SideChatItem) -> some View {
        let selected = model.openSideChat == item.id
        return Button { model.showSideChat(item.id) } label: {
            Label(item.question, systemImage: SideChatSymbol.name)
                .font(.callout).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 180, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(selected ? .primary : .secondary)
                .wash(radius: 7, opacity: selected ? 0.08 : 0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.question)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The open side chat's own conversation, or what a new one is.
private struct SideChatContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.openSideChat != nil, let t = model.sideTranscript {
            let runtime = model.runtime(for: t.sessionID)
            TranscriptTable(transcript: t, generation: t.generation, editingHeight: t.editingHeightChanged,
                            tail: tail(runtime), runtime: runtime, theme: .default,
                            reduceMotion: model.motion.reduceMotion, insets: FloatingInsets(),
                            onOpenChange: { model.showChanges(focus: $0) },
                            intents: TranscriptIntents(), onSendPrompt: { _ in }, onSeenEnd: { _ in })
                .id(ObjectIdentifier(t))
                .overlay {
                    if t.rows.isEmpty, runtime?.pendingPrompt == nil { ProgressView().controlSize(.small) }
                }
        } else {
            VStack(spacing: 10) {
                Image(systemName: SideChatSymbol.name).font(.title2).foregroundStyle(.secondary)
                Text("Ask on the side").font(.headline)
                Text("A side chat is a fork of this Session: it knows the conversation so far and can use tools, "
                     + "and nothing in it changes the Session. It's marked in the transcript where you asked.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The prompt being sent (without its side chat reminder), replies streaming in, approvals.
    private func tail(_ runtime: SessionRuntime?) -> [TailRow] {
        guard let runtime else { return [] }
        var rows: [TailRow] = []
        if let p = runtime.pendingPrompt { rows.append(.prompt(SideChatMarker.display(p))) }
        rows += runtime.inFlight.filter { !$0.isEmpty }.map(TailRow.message)
        rows += runtime.pendingRequests.map(TailRow.request)
        return rows
    }
}

/// "Ask on the side…" for a new side chat, "Follow up…" in an open one. Return sends, Shift-Return starts a
/// new line; while a reply is coming, the button stops it.
private struct SideChatField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var text = ""
    @FocusState private var focused: Bool

    private var busy: Bool { model.runtime(for: model.openSideChat)?.isTurnActive == true }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(model.openSideChat == nil ? "Ask on the side…" : "Follow up…", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.callout).lineLimit(1...8)
                .focused($focused)
                // As tall as the send button, so one line sits centered beside it; more lines grow from there.
                .frame(minHeight: 26)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { text += "\n" } else { submit() }
                    return .handled
                }
            if busy {
                Button { Task { await model.interruptSideChat() } } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.washCircleProminent).controlSize(.small)
                    .help("Stop the reply").accessibilityLabel("Stop")
            } else {
                Button(action: submit) { Image(systemName: "arrow.up") }
                    .buttonStyle(.washCircleProminent).controlSize(.small)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || (model.openSideChat == nil && !model.canStartSideChat))
                    .help("Send (Return)").accessibilityLabel("Send")
            }
        }
        .padding(10)
        .wash(radius: 12, opacity: 0.06)
        .padding(12)
        .onChange(of: model.openSideChat) { focusSoon() }
        .onChange(of: model.sideChatPanelOpen) { if model.sideChatPanelOpen { focusSoon() } }
        .task { focusSoon() }
    }

    private func focusSoon() {
        Task { try? await Task.sleep(for: .milliseconds(120)); focused = true }
    }

    private func submit() {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        text = ""
        Task { await model.askSideChat(q) }
    }
}
