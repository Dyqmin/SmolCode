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

    var body: some View {
        Group {
            switch content {
            case .prompt(let text, _):
                PromptBubble(text: text)

            case .assistant(let blocks, let thinking, let unsupported):
                VStack(alignment: .leading, spacing: 8) {
                    if let thinking {
                        Disclosure(title: "Thinking", systemImage: "brain", expanded: expanded, toggle: toggle) {
                            Text(thinking).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MarkdownView(blocks: blocks)
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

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
                    Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.caption)
                    Text(raw).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                }

            case .missing:
                Text("This line couldn't be read.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, isPrompt ? 20 : 4)
        .padding(.bottom, 4)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage).foregroundStyle(tint).frame(width: 16)
                    Text(title).foregroundStyle(tint == .secondary ? .secondary : tint).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.callout)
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
            if expanded { content() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(step.name).font(.callout.weight(.medium))
                Text(step.detail).font(step.isToolCall ? .system(size: 12, design: .monospaced) : .callout)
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
                    .font(step.isToolCall ? .system(size: 11, design: .monospaced) : .callout)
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

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 72)  // keeps the bubble at most ~85% of the readable column
            Text(text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .wash(radius: 14, opacity: 0.08)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(text)")
    }
}
