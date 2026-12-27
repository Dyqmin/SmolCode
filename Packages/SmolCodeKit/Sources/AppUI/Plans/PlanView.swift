import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

/// The Plan view (component `planView`, ADR 0072): the plan the agent proposed, beside the transcript like the
/// diff view. Selecting text offers "Add a comment"; comments go with Revise.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

    var body: some View {
        let isWaiting = model.plans.pending(in: model.selectedSessionID) != nil
        Group {
            if let id = model.selectedSessionID, let plan = model.plans.pending(in: id) {
                content(plan, in: id)
            } else {
                ContentUnavailableView {
                    Label("No plan waiting", systemImage: "list.bullet.clipboard")
                } description: {
                    Text("Use /plan to have \(model.agentName(model.selectedSessionID)) plan before changing anything.")
                } actions: {
                    Button("Back to Transcript", action: model.plans.hide).buttonStyle(.wash)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)  // else the composer gets as narrow as this text
            }
        }
        // Whatever took the plan away (a message instead of an answer, a stop): the transcript shows what comes next.
        .onChange(of: isWaiting) { _, waits in if !waits, model.plans.isShown { model.plans.hide() } }
    }

    private func content(_ plan: ProposedPlan, in id: SessionID) -> some View {
        let comments = model.plans.comments(on: plan, in: id)
        return VStack(alignment: .leading, spacing: theme.spacing.m) {
            HStack(spacing: theme.spacing.s) {
                Label("Plan", systemImage: "list.bullet.clipboard").font(.ui(.headline))
                Spacer()
                Button("Back to Transcript", action: model.plans.hide).buttonStyle(.wash).keyboardShortcut(.cancelAction)
            }
            Label("Select any text to leave a comment for \(model.agentName(id))", systemImage: "text.bubble")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
            PlanTextView(markdown: plan.text, comments: comments, fontSize: theme.type.prose) { comment in
                model.plans.add(comment, to: plan, in: id)
            }
            .id(plan.id)
            if !comments.isEmpty {
                PlanCommentList(comments: comments) { model.plans.removeComment($0, in: id) }
            }
            PlanDecisionBar(agent: model.agentName(id), choices: model.plans.choices(in: id), commentCount: comments.count) { answer in
                Task { await model.plans.answer(answer, to: plan, in: id) }
            }
        }
        .frame(maxWidth: 860, alignment: .leading)
        .padding(.horizontal, theme.spacing.xl)
        .padding(.top, insets.safeTop + insets.top + theme.spacing.m)
        .padding(.bottom, insets.bottom + theme.spacing.m)
        .frame(maxWidth: .infinity)
    }
}

/// The comments on a plan, each with its quote, removable.
struct PlanCommentList: View {
    @Environment(\.theme) private var theme
    let comments: [PlanComment]
    let remove: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                ForEach(comments) { c in
                    HStack(alignment: .top, spacing: theme.spacing.s) {
                        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                            Text(c.quote).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(2)
                                .padding(.leading, theme.spacing.s)
                                .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 2) }
                            Text(c.text).font(.ui(.callout)).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        RemoveButton(help: "Remove this comment", accessibilityLabel: "Remove comment") { remove(c.id) }
                    }
                }
            }
            .padding(theme.spacing.m)
        }
        .frame(maxHeight: 140)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous))
    }
}

/// The card of a proposed plan (ADR 0072): its title, a link to read it, and the answers. Read and answered where it was written, so for a nested
/// Session's (`from`, ADR 0206) there's only the way there.
struct ProposedPlanCard: View {
    let plan: ProposedPlan
    let agent: String
    let choices: PlanChoices?
    let actions: PlanCardActions
    var from: (title: String, open: () -> Void)? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        NeedsYouCard(title: "\(agent) proposed a plan", symbol: "list.bullet.clipboard", from: from) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.title).font(.ui(.callout)).foregroundStyle(.textSecondary).lineLimit(2)
                Spacer()
                if from == nil {
                    Button(action: actions.open) { Text("Open plan").foregroundStyle(Color(nsColor: .linkColor)) }
                        .buttonStyle(.plain).accessibilityAddTraits(.isLink)
                }
            }
            if let from {
                HStack {
                    Spacer()
                    Button("Open Session", action: from.open).buttonStyle(.washProminent)
                }
            } else {
                PlanDecisionBar(agent: agent, choices: choices, commentCount: actions.commentCount(), decide: actions.answer)
            }
        }
    }
}

/// What the card of a proposed plan does.
struct PlanCardActions {
    var open: () -> Void
    var commentCount: () -> Int
    var answer: (PlanAnswer) -> Void
}

/// Reject, Revise…, Accept, Accept and use another mode (ADR 0072). Shared by the plan's card and the Plan view.
struct PlanDecisionBar: View {
    let agent: String
    let choices: PlanChoices?
    let commentCount: Int
    let decide: (PlanAnswer) -> Void
    @State private var revising = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            if revising {
                HStack(spacing: theme.spacing.s) {
                    MessageField(placeholder: commentCount > 0 ? "Anything else? (optional)" : "What should change?",
                                 lineLimit: 1...5, sendHelp: "Send the revision (Return)", allowsEmpty: commentCount > 0,
                                 onCancel: { revising = false }) { send($0) }
                        .messageFieldSurface(theme)
                    Button("Cancel") { revising = false }.buttonStyle(.wash)
                }
            }
            HStack(spacing: theme.spacing.s) {
                Button("Reject") { decide(.reject) }.buttonStyle(.wash)
                    .help("Don't follow this plan; \(agent) stops and waits")
                Button(commentCount > 0 ? "Revise with \(commentCount) comment\(commentCount == 1 ? "" : "s")…" : "Revise…") {
                    revising = true
                }
                .buttonStyle(.wash).disabled(revising)
                .help("Keep planning, with your comments")
                if commentCount > 0 {
                    Text("Comments go with Revise").font(.ui(.caption)).foregroundStyle(.textTertiary)
                }
                Spacer()
                acceptButtons
            }
        }
    }

    @ViewBuilder private var acceptButtons: some View {
        let modes = choices?.modes ?? []
        let accept = Button("Accept") { decide(.accept(then: nil)) }.help(choices?.acceptSummary ?? "")
        if let first = modes.first {
            accept.buttonStyle(.wash)
            if modes.count == 1 {
                Button(first.acceptTitle) { decide(.accept(then: first)) }.buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
            } else {
                Menu {
                    ForEach(modes.dropFirst()) { mode in Button(mode.acceptTitle) { decide(.accept(then: mode)) } }
                } label: {
                    Text(first.acceptTitle)
                } primaryAction: {
                    decide(.accept(then: first))
                }
                .menuStyle(.button).buttonStyle(.washProminent).fixedSize()
                .keyboardShortcut(.defaultAction)
            }
        } else {
            accept.buttonStyle(.washProminent).keyboardShortcut(.defaultAction)
        }
    }

    private func send(_ note: String) {
        decide(.revise(note))
        revising = false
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

/// "Add a comment" (a `MessageField`): Return adds, Escape closes.
struct PlanCommentField: View {
    let done: (String?) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        MessageField(placeholder: "Add a comment", font: .ui(.body), lineLimit: 1...6, sendHelp: "Add comment (Return)",
                     sendLabel: "Add comment", onCancel: { done(nil) }) { done($0) }
            .padding(theme.spacing.m)
            .frame(width: 320)
    }
}

/// Markdown blocks as an `NSAttributedString` for the Plan view: the transcript's look, in AppKit text so the
/// selection is real text.
@MainActor enum PlanText {
    static func attributed(_ blocks: [MarkdownBlock], size: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = NSFont.reply(size: size)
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
                let font = NSFont.reply(size: size + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold)  // raw: headings step up from prose
                append(inline(s, font: font), style(before: 8, after: 6))
            case .code(_, let code, _):
                let s = NSAttributedString(string: code, attributes: [
                    .font: NSFont.replyMono(size: size - 2, weight: .regular),  // raw: code a step below prose
                    .backgroundColor: NSColor.labelColor.withAlphaComponent(0.06),
                    .foregroundColor: ThemeText.color(.primary),
                ])
                append(s, style(indent: 8))
            case .listItem(let depth, let marker, let s):
                let indent = CGFloat(depth) * 18
                let line = NSMutableAttributedString(string: "\(marker)\t", attributes: [.font: body, .foregroundColor: ThemeText.color(.secondary)])
                line.append(inline(s, font: body))
                append(line, style(indent: indent, head: indent + 20, after: 4))
            case .quote(let s):
                let line = NSMutableAttributedString(attributedString: inline(s, font: body))
                line.addAttribute(.foregroundColor, value: ThemeText.color(.secondary), range: NSRange(location: 0, length: line.length))
                append(line, style(indent: 14))
            case .rule:
                append(NSAttributedString(string: "———", attributes: [.font: body, .foregroundColor: ThemeText.color(.tertiary)]), style())
            case .table(let header, let rows):
                let mono = NSFont.replyMono(size: size - 2, weight: .regular)  // raw: code a step below prose
                let text = ([header] + rows).map { $0.map { String($0.characters) }.joined(separator: "  |  ") }.joined(separator: "\n")
                append(NSAttributedString(string: text, attributes: [.font: mono, .foregroundColor: ThemeText.color(.primary)]), style())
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
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: ThemeText.color(.primary)]
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                f = NSFont.replyMono(size: font.pointSize - 1, weight: .regular)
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
