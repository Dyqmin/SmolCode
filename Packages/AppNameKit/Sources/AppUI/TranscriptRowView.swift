import Layouts
import ReadModel
import SwiftUI

/// One transcript row. Prose at full weight; tool runs as one quiet line until expanded; errors expanded and
/// marked with color and an icon (never color alone).
struct TranscriptRowView: View {
    let row: TranscriptRow
    let content: RowContent
    let expanded: Bool
    /// Step results the user opened, keyed by step index.
    let openSteps: Set<Int>
    let toggle: () -> Void
    let toggleStep: (Int) -> Void
    /// Opens a changed file in the Changes view.
    var openChange: (String) -> Void = { _ in }
    /// Starts a fork that keeps the conversation up to this reply (ADR 0039).
    var forkFromHere: () -> Void = {}
    /// Off in previews (Session search): no hover button, no "Fork from here" action.
    var allowsFork = true
    /// A visual's reported height, and where it reports it (ADR 0053).
    var visualHeight: CGFloat? = nil
    var onVisualHeight: (CGFloat) -> Void = { _ in }
    /// A visual's `sendPrompt()`: the text goes into the composer, not straight to Claude.
    var sendPrompt: (String) -> Void = { _ in }
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            switch content {
            case .prompt(let text, _):
                PromptBubble(text: text)

            case .assistant(let blocks, let thinking, let unsupported):
                VStack(alignment: .leading, spacing: theme.type.blockSpacing) {
                    if let thinking {
                        Disclosure(title: "Thinking", systemImage: "brain", expanded: expanded, toggle: toggle) {
                            Text(thinking).font(.system(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MarkdownView(blocks: blocks)
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityAction(named: "Fork from here") { if allowsFork { forkFromHere() } }
                .overlay(alignment: .topTrailing) {
                    // Floating over the row's trailing edge on hover, so it never changes the row's height
                    // (right-click belongs to the selectable text).
                    // Always in the hierarchy, faded in on hover: removing it would drop a click whose
                    // mouse-down briefly ends the hover.
                    Button(action: forkFromHere) { Image(systemName: "arrow.triangle.branch") }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .help("Fork from here: a new Session that keeps the conversation up to this reply")
                        .accessibilityHidden(true)  // VoiceOver uses the row's "Fork from here" action
                        .opacity(hovering && allowsFork ? 1 : 0)
                        .allowsHitTesting(allowsFork)
                }
                // After the overlay, so moving onto the button still counts as hovering the reply.
                .onHover { hovering = $0 }

            case .toolRun(let summary, let steps, let hasError):
                let onlyThinking = steps.allSatisfy { !$0.isToolCall && $0.name == "Thinking" }
                Disclosure(title: summary, systemImage: hasError ? "exclamationmark.triangle.fill" : onlyThinking ? "brain" : "hammer",
                           tint: hasError ? .red : .secondary, expanded: expanded || hasError, toggle: hasError ? {} : toggle) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(steps.indices, id: \.self) { i in
                            StepView(step: steps[i], open: openSteps.contains(i) != steps[i].isError, openChange: openChange) { toggleStep(i) }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: 10, tint: hasError ? .red : nil, opacity: 0.04)
                }

            case .compaction(let trigger, let preTokens):
                HStack(spacing: 8) {
                    VStack { Divider() }
                    Label(compactionLabel(trigger, preTokens), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                    VStack { Divider() }
                }
                .accessibilityElement(children: .combine)

            case .compactSummary(let text):
                Disclosure(title: "Summary of the earlier conversation", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) {
                    Text(text).font(.system(size: theme.type.secondary)).lineSpacing(4).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.caption)
                    Text(raw).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                }

            case .visual(let title, let code):
                VisualRow(title: title, code: code, reportedHeight: visualHeight, onHeight: onVisualHeight, sendPrompt: sendPrompt)

            case .missing:
                Text("This line couldn't be read.").font(.caption).foregroundStyle(.secondary)
            }
        }
        // Desktop-like rhythm: replies and step groups 8 pt apart each side, a new prompt 28 pt below the turn.
        .padding(.top, isPrompt ? 28 : 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isPrompt: Bool { if case .prompt = content { true } else { false } }

    private func compactionLabel(_ trigger: String?, _ preTokens: Int?) -> String {
        var parts = ["Conversation compacted"]
        if let trigger { parts.append(trigger) }
        if let preTokens { parts.append("\(preTokens / 1000)k tokens before") }
        return parts.joined(separator: " · ")
    }
}

/// A row that opens space for its content on demand.
struct Disclosure<Content: View>: View {
    var title: String
    var systemImage: String
    var tint: Color = .secondary
    var expanded: Bool
    var toggle: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage).foregroundStyle(tint).frame(width: 16)
                    Text(title).foregroundStyle(tint == .secondary ? .secondary : tint).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.system(size: theme.type.secondary))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.leading, -6)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            if expanded { content().padding(.top, 2) }
        }
    }
}

/// One tool call: its name and key input; the result is laid out only when expanded.
struct StepView: View {
    let step: RowContent.StepContent
    /// Errors start open; a toggle flips that.
    let open: Bool
    var openChange: (String) -> Void = { _ in }
    let toggle: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(step.name).font(.system(size: theme.type.secondary, weight: .medium))
                Text(step.detail).font(step.isToolCall ? .system(size: theme.type.code - 1, design: .monospaced) : .system(size: theme.type.secondary))
                    .foregroundStyle(.secondary).lineLimit(2)
                if step.isError { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed") }
                Spacer(minLength: 0)
                if let file = step.changedFile, !step.isError {
                    Button("Show diff") { openChange(file) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(Color.accentColor)
                }
                if step.result != nil {
                    Button(step.isToolCall ? (open ? "Hide result" : "Show result") : (open ? "Hide" : "Show"), action: toggle)
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
            }
            if open, let result = step.result {
                Text(result)
                    .font(step.isToolCall ? .system(size: theme.type.code - 1, design: .monospaced) : .system(size: theme.type.secondary))
                    .lineSpacing(step.isToolCall ? 2 : 4)
                    .foregroundStyle(step.isError ? .red : .secondary)
                    .lineLimit(40)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: 6, opacity: 0.05)
            }
        }
    }
}

/// Your prompt: a wash bubble on the trailing side, at most 85% of the column (visual-design.md).
struct PromptBubble: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 72)  // keeps the bubble at most ~85% of the readable column
            Text(text)
                .font(.system(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .wash(radius: 16, opacity: 0.08)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
    }
}
