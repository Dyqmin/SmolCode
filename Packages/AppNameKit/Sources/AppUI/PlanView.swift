import AppKit
import Layouts
import Runners
import SwiftUI

/// The Plan view (component `planView`, ADR 0072): the plan Claude proposed, beside the transcript like the
/// diff view. Selecting text offers "Add a comment"; comments go with Revise.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if let request = model.pendingPlanRequest {
                content(request)
            } else {
                ContentUnavailableView {
                    Label("No plan waiting", systemImage: "list.bullet.clipboard")
                } description: {
                    Text("Use /plan to have Claude plan before changing anything.")
                } actions: {
                    Button("Back to Transcript", action: model.closePlan).buttonStyle(.wash)
                }
            }
        }
    }

    private func content(_ request: ToolPermissionRequest) -> some View {
        let comments = model.planComments(request.requestID)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Plan", systemImage: "list.bullet.clipboard").font(.headline)
                Spacer()
                Button("Back to Transcript", action: model.closePlan).buttonStyle(.wash).keyboardShortcut(.cancelAction)
            }
            Label("Select any text to leave a comment for Claude", systemImage: "text.bubble")
                .font(.caption).foregroundStyle(.secondary)
            PlanTextView(markdown: request.planText, comments: comments, fontSize: theme.type.prose) { comment in
                model.addPlanComment(comment, to: request)
            }
            .id(request.requestID)
            if !comments.isEmpty {
                PlanCommentList(comments: comments) { model.removePlanComment($0) }
            }
            PlanDecisionBar(commentCount: comments.count) { decision in
                Task { await model.decide(decision, on: request) }
            }
        }
        .frame(maxWidth: 860, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, insets.safeTop + insets.top + 12)
        .padding(.bottom, insets.bottom + 12)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// The comments on a plan, each with its quote, removable.
struct PlanCommentList: View {
    let comments: [PlanComment]
    let remove: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(comments) { c in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.quote).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                .padding(.leading, 6)
                                .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 2) }
                            Text(c.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button { remove(c.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).font(.caption)
                            .help("Remove this comment").accessibilityLabel("Remove comment")
                    }
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 140)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Reject, Revise…, Accept, Accept and use auto mode (ADR 0072). Shared by the approval card and the Plan view.
struct PlanDecisionBar: View {
    let commentCount: Int
    let decide: (PlanDecision) -> Void
    @State private var revising = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if revising {
                HStack(spacing: 8) {
                    TextField(commentCount > 0 ? "Anything else? (optional)" : "What should change?", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...5)
                        .onSubmit(send)
                    Button("Send", action: send).buttonStyle(.washProminent)
                        .disabled(commentCount == 0 && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { revising = false }.buttonStyle(.wash)
                }
            }
            HStack(spacing: 8) {
                Button("Reject") { decide(.reject) }.buttonStyle(.wash)
                    .help("Don't follow this plan; Claude stops and waits")
                Button(commentCount > 0 ? "Revise with \(commentCount) comment\(commentCount == 1 ? "" : "s")…" : "Revise…") {
                    revising = true
                }
                .buttonStyle(.wash).disabled(revising)
                .help("Keep planning, with your comments")
                if commentCount > 0 {
                    Text("Comments go with Revise").font(.caption).foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Accept") { decide(.accept) }.buttonStyle(.wash)
                    .help("Start; Claude asks before each edit")
                Menu {
                    Button("Accept and allow edits") { decide(.acceptAnd(mode: "acceptEdits")) }
                } label: {
                    Text("Accept and use auto mode")
                } primaryAction: {
                    decide(.acceptAnd(mode: "auto"))
                }
                .menuStyle(.button).buttonStyle(.washProminent).fixedSize()
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func send() {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commentCount > 0 || !trimmed.isEmpty else { return }
        decide(.revise(note: trimmed))
        revising = false
        note = ""
    }
}

// MARK: The plan's text

/// The plan's Markdown in a read-only `NSTextView`, so the exact selection can be quoted. When a selection
/// settles (mouse up, a short pause), a popover under it asks for a comment. Commented text is marked.
struct PlanTextView: NSViewRepresentable {
    let markdown: String
    let comments: [PlanComment]
    let fontSize: CGFloat
    let add: (PlanComment) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 4, height: 8)
        text.delegate = context.coordinator
        text.textStorage?.setAttributedString(PlanText.attributed(MarkdownBlocks.parse(markdown), size: fontSize))
        context.coordinator.textView = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.add = add
        guard let text = scroll.documentView as? NSTextView, let layout = text.layoutManager,
              let storage = text.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        for c in comments where NSMaxRange(c.range) <= storage.length {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.22),
                                         forCharacterRange: c.range)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var textView: NSTextView?
        var add: (PlanComment) -> Void = { _ in }
        private var pending: Task<Void, Never>?
        private var popover: NSPopover?

        func textViewDidChangeSelection(_ notification: Notification) {
            pending?.cancel()
            pending = Task { [weak self] in
                // Wait until the drag ends and the selection rests.
                while NSEvent.pressedMouseButtons != 0 {
                    try? await Task.sleep(for: .milliseconds(80))
                    if Task.isCancelled { return }
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.offerComment()
            }
        }

        private func offerComment() {
            guard let text = textView, let window = text.window, window.isKeyWindow,
                  let range = text.selectedRanges.first?.rangeValue, range.length > 0,
                  let layout = text.layoutManager, let container = text.textContainer else { return }
            let quote = (text.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !quote.isEmpty else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += text.textContainerOrigin.x
            rect.origin.y += text.textContainerOrigin.y
            popover?.close()
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = NSHostingController(rootView: PlanCommentField { [weak self, weak popover] comment in
                popover?.close()
                guard let comment else { return }
                self?.add(PlanComment(quote: quote, text: comment, range: range))
                self?.textView?.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            })
            popover.show(relativeTo: rect, of: text, preferredEdge: .maxY)
            self.popover = popover
        }
    }
}

/// "Add a comment": Return adds, Escape closes.
struct PlanCommentField: View {
    let done: (String?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Add a comment", text: $text, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { text += "\n" } else { submit() }
                    return .handled
                }
                .onExitCommand { done(nil) }
            Button(action: submit) { Image(systemName: "arrow.up") }
                .buttonStyle(.washCircleProminent).controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Add comment")
        }
        .padding(12)
        .frame(width: 320)
        // After the row is in the window: focusing in onAppear is too early, and the composer keeps the keys.
        .task { try? await Task.sleep(for: .milliseconds(120)); focused = true }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        done(t)
    }
}

/// Markdown blocks as an `NSAttributedString` for the Plan view: the transcript's look, in AppKit text so the
/// selection is real text.
enum PlanText {
    static func attributed(_ blocks: [MarkdownBlock], size: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: size)
        func style(indent: CGFloat = 0, head: CGFloat? = nil, before: CGFloat = 0, after: CGFloat = 8) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = indent
            p.headIndent = head ?? indent
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = 2
            if let head { p.tabStops = [NSTextTab(textAlignment: .left, location: head)] }
            return p
        }
        func append(_ s: NSAttributedString, _ p: NSParagraphStyle) {
            let line = NSMutableAttributedString(attributedString: s)
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
            out.append(line)
        }
        for block in blocks {
            switch block {
            case .paragraph(let s):
                append(inline(s, font: body), style())
            case .heading(let level, let s):
                let font = NSFont.systemFont(ofSize: size + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold)
                append(inline(s, font: font), style(before: 8, after: 6))
            case .code(_, let code, _):
                let s = NSAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: size - 2, weight: .regular),
                    .backgroundColor: NSColor.labelColor.withAlphaComponent(0.06),
                    .foregroundColor: NSColor.labelColor,
                ])
                append(s, style(indent: 8))
            case .listItem(let depth, let marker, let s):
                let indent = CGFloat(depth) * 18
                let line = NSMutableAttributedString(string: "\(marker)\t", attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inline(s, font: body))
                append(line, style(indent: indent, head: indent + 20, after: 4))
            case .quote(let s):
                let line = NSMutableAttributedString(attributedString: inline(s, font: body))
                line.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: line.length))
                append(line, style(indent: 14))
            case .rule:
                append(NSAttributedString(string: "———", attributes: [.font: body, .foregroundColor: NSColor.tertiaryLabelColor]), style())
            case .table(let header, let rows):
                let mono = NSFont.monospacedSystemFont(ofSize: size - 2, weight: .regular)
                let text = ([header] + rows).map { $0.map { String($0.characters) }.joined(separator: "  |  ") }.joined(separator: "\n")
                append(NSAttributedString(string: text, attributes: [.font: mono, .foregroundColor: NSColor.labelColor]), style())
            }
        }
        return out
    }

    /// Inline runs: bold, italic, code (monospaced on a light chip), links, strikethrough.
    static func inline(_ s: AttributedString, font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in s.runs {
            let text = String(s[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.labelColor]
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                f = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
            }
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if !traits.isEmpty {
                f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)), size: f.pointSize) ?? f
            }
            attrs[.font] = f
            if let link = run.link { attrs[.link] = link }
            if run.strikethroughStyle != nil { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }
}
