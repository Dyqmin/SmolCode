import AppCore
import Git
import Layouts
import ReadModel
import SessionIndex
import SwiftUI

/// What a `start_session` call's row shows (ADR 0205): the app's record of it, and what changes its height.
struct NestedCard: Equatable {
    enum Look: Equatable {
        case offer, suggestion
        /// The nested Session, or the place it takes once a process slot is free.
        case child
        /// One dim line: the title and what became of it.
        case line(String)
    }

    var record: NestedSessionRecord
    var look: Look
    /// It would start in this folder while Claude still works here.
    var sharesBusyFolder: Bool

    init(_ r: NestedSessionRecord, toolUse: String, offerOpen: Bool, parentWorks: Bool) {
        record = r
        let isCard = r.toolUseId == toolUse
        look = switch r.state {
        case .open where offerOpen: .offer
        case .open where isCard: .suggestion
        case .open: .line("Couldn’t start")
        case .started, .waiting: (r.startToolUseId ?? r.toolUseId) == toolUse ? .child : .line("New session")
        case .accepted: .line("New session")
        case .here: .line("Done here")
        case .dismissed: .line("Dismissed")
        case .withdrawn: .line("Withdrawn")
        case .expired: .line(r.kind == .handOff ? "Couldn’t move" : "Not answered")
        }
        sharesBusyFolder = look == .suggestion && !r.worktree && parentWorks
    }

    /// For the row's height: everything that adds or wraps a line.
    var signature: String { "\(look)|\(record.title)|\(record.problem ?? "")|\(record.worktree)|\(sharesBusyFolder)" }
}

struct NestedSessionRow: View {
    let card: NestedCard?
    /// From the call itself: shown while the app has no record of it (another app's transcript, a refused call).
    let title: String
    let model: AppModel?
    @Environment(\.theme) private var theme

    var body: some View {
        if let card {
            switch card.look {
            case .offer: NestedOfferCard(record: card.record, model: model)
            case .suggestion: NestedSuggestionCard(card: card, model: model)
            case .child: NestedChildRow(record: card.record, model: model)
            case .line(let what): line(card.record.title, what)
            }
        } else {
            line(title, nil)
        }
    }

    private func line(_ title: String, _ what: String?) -> some View {
        HStack(spacing: theme.spacing.s) {
            Text(title).lineLimit(1).foregroundStyle(.textSecondary)
            if let what { Text(what).foregroundStyle(.textTertiary).fixedSize() }
        }
        .font(.ui(size: theme.type.secondary))
        .accessibilityElement(children: .combine)
    }
}

/// "Start this in its own session?" Claude's call waits for the answer.
private struct NestedOfferCard: View {
    let record: NestedSessionRecord
    let model: AppModel?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Text("Start this in its own Session?").font(.ui(.caption)).foregroundStyle(.textSecondary)
            Text(record.title).font(.reply(size: theme.type.secondary)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            NestedPlaceLine(record: record)
            HStack(spacing: theme.spacing.s) {
                NestedOptionsButton(record: record, model: model)
                NestedDontAskButton(id: record.id, model: model)
                Spacer(minLength: theme.spacing.s)
                Button { model?.answerOffer(record.id, .here) } label: {
                    HStack(spacing: theme.spacing.s) { Text("Do it here"); KeyCap("Esc") }
                }
                .buttonStyle(.wash).help("\(record.agentName(model)) does it in this Session (Esc with an empty message field)")
                Button { model?.answerOffer(record.id, .newSession) } label: {
                    HStack(spacing: theme.spacing.s) {
                        Text("New Session")
                        HStack(spacing: theme.spacing.xxs) { KeyCap("⌘", onFill: true); KeyCap("↩", onFill: true) }
                    }
                }
                .buttonStyle(.washProminent).help("\(record.agentName(model)) writes the brief and starts it (⌘↩ with an empty message field)")
            }
            .padding(.top, theme.spacing.xs)
        }
        .nestedCard(theme)
        .accessibilityElement(children: .contain).accessibilityLabel("Start this in its own Session? \(record.title)")
    }
}

/// Claude's own idea: nothing runs until the user starts it.
private struct NestedSuggestionCard: View {
    let card: NestedCard
    let model: AppModel?
    @State private var clicked = false
    @Environment(\.theme) private var theme

    var body: some View {
        let r = card.record
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Text("Suggested task").font(.ui(.caption)).foregroundStyle(.textSecondary)
            Text(r.title).font(.reply(size: theme.type.secondary)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let prompt = r.prompt {
                Text((prompt.split(whereSeparator: \.isNewline).joined(separator: " ")).replacing("`", with: ""))
                    .font(.reply(size: theme.type.secondary)).foregroundStyle(.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            NestedPlaceLine(record: r)
            if card.sharesBusyFolder {
                Label("\(r.agentName(model)) is still working in this folder: both could edit the same files.", systemImage: "exclamationmark.triangle")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = r.problem {
                Label("Couldn’t start: \(problem)", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(TintedIconLabelStyle(tint: .red)).font(.ui(.caption))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: theme.spacing.s) {
                NestedOptionsButton(record: r, model: model)
                Spacer(minLength: theme.spacing.s)
                Button("Do it here") { run { await $0.doSuggestionHere(r.id) } }
                    .buttonStyle(.wash).help("Asks \(r.agentName(model)) to do it in this Session")
                Button("Start Session") { run { await $0.startSuggestion(r.id) } }
                    .buttonStyle(.washProminent).help("Starts it now; this Session goes on")
            }
            .disabled(clicked || model == nil)
            .padding(.top, theme.spacing.xs)
        }
        .nestedCard(theme)
        .overlay(alignment: .topTrailing) {
            Button { model?.dismissSuggestion(r.id) } label: {
                Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold))
            }
            .buttonStyle(.washCircle).disabled(clicked)
            .help("Dismiss. \(r.agentName(model)) hears of it with your next message").accessibilityLabel("Dismiss suggested task")
            .padding(theme.spacing.s)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Suggested task: \(r.title)")
    }

    private func run(_ action: @escaping @MainActor (AppModel) async -> Void) {
        guard let model, !clicked else { return }
        clicked = true
        Task { await action(model); clicked = false }
    }
}

/// The card says where the Session will work: it's the one option that can cost the user something.
private struct NestedPlaceLine: View {
    let record: NestedSessionRecord

    var body: some View {
        Label(record.worktree ? "New worktree" : "In this folder", systemImage: record.worktree ? "arrow.triangle.branch" : "folder")
            .font(.ui(.caption)).foregroundStyle(.textSecondary)
    }
}

/// A nested Session in its parent's transcript: title, what it does now, model, Attention dot. A click opens it. Its
/// lines never wrap, so its live text changes no row height.
private struct NestedChildRow: View {
    let record: NestedSessionRecord
    let model: AppModel?
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        let child = record.state == .started ? record.child : nil
        let status = child.flatMap { model?.nestedStatus($0) } ?? NestedStatus(state: .idle, line: "Waiting to start")
        Button { if let child { model?.openForkParent(child) } } label: {
            HStack(spacing: theme.spacing.m) {
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text(record.title).font(.ui(size: theme.type.secondary)).lineLimit(1)
                    Text(status.line).font(.ui(.caption)).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(status.needsInput ? AnyShapeStyle(ThemeColor.attention(.needsYou).color) : AnyShapeStyle(.textSecondary))
                }
                Spacer(minLength: theme.spacing.s)
                if let child, let name = model?.currentModelName(child), name != "Model" {  // "Model": not known yet
                    Text(name).font(.ui(.caption)).foregroundStyle(.textTertiary).fixedSize()
                }
                AttentionDot(state: status.state, size: CacheRingDot.dotSize)
                if child != nil {
                    Image(systemName: "chevron.right").font(.ui(.caption2).weight(.semibold)).foregroundStyle(.textTertiary)
                } else {
                    Button { model?.dismissSuggestion(record.id) } label: { Image(systemName: "xmark").font(.ui(size: theme.type.uiCaption, weight: .semibold)) }
                        .buttonStyle(.washCircle).help("Don’t start it").accessibilityLabel("Don’t start it")
                }
            }
            .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: theme.radius.bubble, opacity: hovering && child != nil ? Wash.hover : 0.04)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(child == nil ? "Starts when one of the running Sessions is done" : "Open “\(record.title)”")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Nested Session \(record.title), \(status.line)")
    }
}

private struct NestedOptionsButton: View {
    let record: NestedSessionRecord
    let model: AppModel?
    @State private var open = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button("Options") { open.toggle() }
            .buttonStyle(.wash).disabled(model == nil)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                if let model { NestedOptionsForm(id: record.id, model: model).themedPresentation(theme) }
            }
    }
}

/// "Don't ask again": answers this offer and every later one the same way (ADR 0210).
private struct NestedDontAskButton: View {
    let id: String
    let model: AppModel?
    @State private var open = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                Text("Don’t ask again").lineLimit(1)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(.wash).fixedSize().disabled(model == nil)
        .help("Answers this card and every later one the same way")
        .accessibilityLabel("Don’t ask again")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                ForEach([NestedOfferPolicy.newSession, .here]) { policy in
                    MenuRow(selected: false) {
                        open = false
                        model?.alwaysAnswerOffers(id, policy)
                    } label: {
                        Text(policy.title)
                        Spacer(minLength: theme.spacing.s)
                    }
                }
                Text("You can change this in Settings").font(.ui(.caption)).foregroundStyle(.textTertiary)
                    .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            }
            .padding(theme.spacing.s)
            .frame(width: 260)
            .themedPresentation(theme)
        }
    }
}

/// Where and how a nested Session runs; everything starts as this Session's.
private struct NestedOptionsForm: View {
    let id: String
    let model: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        if let r = model.nested.records[id] {
            let options = Binding(get: { model.nestedOptions(r) }, set: { model.setNestedOptions($0, of: id) })
            let folder = model.cwd(of: r.parent), hasRepo = folder.flatMap(GitRepo.find(containing:)) != nil
            let codex = model.isCodex(r.parent), catalog = model.codexCatalog
            let models = codex ? (catalog?.models ?? []).map { (id: $0.id, name: $0.name) } : AppModel.mainModels.map { (id: $0.alias, name: $0.name) }
            let efforts = codex ? (catalog?.model(r.model ?? model.codexModel(r.parent))?.efforts ?? []).map(EffortChoice.init(codex:))
                : EffortLevel.allCases.map { EffortChoice($0) }
            Form {
                LabeledContent("Folder", value: folder?.lastPathComponent ?? "Unknown")
                Toggle("New worktree", isOn: options.worktree).disabled(!hasRepo)
                    .help(hasRepo ? "Its own checkout on a new branch, in .claude/worktrees" : "This folder isn’t a git repository")
                Picker("Model", selection: options.model) {
                    Text("Same as here (\(model.currentModelName(r.parent)))").tag(String?.none)
                    ForEach(models, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                    if let own = r.model, !models.contains(where: { $0.id == own }) { Text(codex ? own : ModelName.display(own)).tag(String?.some(own)) }
                }
                Picker("Effort", selection: options.effort) {
                    Text("Same as here" + ((codex ? model.codexEffort(r.parent)?.name : model.currentEffort(r.parent)?.name).map { " (\($0))" } ?? "")).tag(String?.none)
                    ForEach(efforts) { Text($0.name).tag(String?.some($0.id)) }
                }
                Picker("Permissions", selection: options.mode) {
                    Text("Same as here" + (model.currentMode(r.parent).map { " (\($0.name))" } ?? "")).tag(SessionMode?.none)
                    ForEach(model.modes(for: r.parent)) { Text($0.name).tag(SessionMode?.some($0)) }
                }
            }
            .font(.ui(size: theme.type.ui))
            .padding(theme.spacing.m)
            .frame(width: 320)
        }
    }
}

/// A nested Session's first prompt: who started it, then the task, with the context folded away.
struct NestedBriefView: View {
    let brief: NestedBrief
    let timestamp: Date?
    /// The Session that started it, when the app knows.
    let parent: ForkMarker?
    var openParent: (SessionID) -> Void = { _ in }
    var agent = Harness.claudeCode.agentName
    let expanded: Bool
    let toggle: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(spacing: theme.spacing.xs) {
                // Without background it's a fork: the conversation above came along (ADR 0211).
                Text((brief.background.isEmpty ? "Forked by \(agent)" : "Started by \(agent)") + (parent == nil ? "" : " from")).fixedSize()
                if let parent {
                    Button { openParent(parent.parent) } label: { Text(parent.title).underline().lineLimit(1).truncationMode(.tail) }
                        .buttonStyle(.plain).help("Open “\(parent.title)”")
                }
                if let timestamp { Text("· \(RelativeTime.ago(timestamp))").foregroundStyle(.textTertiary).fixedSize() }
            }
            .font(.reply(size: theme.type.secondary)).foregroundStyle(.textSecondary)
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                Text("Task").font(.ui(.caption)).foregroundStyle(.textSecondary)
                prose(brief.task)
                if !brief.background.isEmpty {
                    Disclosure(title: "Context", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) { prose(brief.background) }
                }
            }
            .nestedCard(theme)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func prose(_ text: String) -> some View {
        MarkdownView(blocks: StreamingMarkdown.blocks(text)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A follow-up from the Session that started this one: Claude's words, so not the user's bubble (ADR 0206).
struct NestedMessageView: View {
    let message: NestedMessage
    let timestamp: Date?
    var agent = Harness.claudeCode.agentName
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack(spacing: theme.spacing.xs) {
                Text("Message from \(agent) in “\(message.from)”").lineLimit(1).truncationMode(.tail)
                if let timestamp { Text("· \(RelativeTime.ago(timestamp))").foregroundStyle(.textTertiary).fixedSize() }
            }
            .font(.reply(size: theme.type.secondary)).foregroundStyle(.textSecondary)
            MarkdownView(blocks: StreamingMarkdown.blocks(message.body)).frame(maxWidth: .infinity, alignment: .leading)
                .nestedCard(theme)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension NestedSessionRecord {
    /// Who made the card, for its texts.
    @MainActor func agentName(_ model: AppModel?) -> String { model?.agentName(parent) ?? Harness.claudeCode.agentName }
}

private extension View {
    /// The hairline card of a next step (ADR 0143).
    func nestedCard(_ theme: Theme) -> some View {
        padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1).allowsHitTesting(false))
    }
}
