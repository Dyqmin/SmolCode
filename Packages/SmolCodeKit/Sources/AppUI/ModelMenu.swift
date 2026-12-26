import AppCore
import Runners
import SwiftUI

// The agent, model and effort of a Session: one button under the field and its menu, for every harness (ADR 0214).

/// A model as the menu lists it.
struct ModelChoice: Identifiable, Equatable {
    var id: String
    var name: String
    /// What a name alone doesn't say (`opusplan`); only under "More models".
    var note: String?
    var isCurrent: Bool
}

/// What the menu offers for a Session's agent.
struct ModelMenuContent: Equatable {
    var main: [ModelChoice]
    var more: [ModelChoice]
    /// Lowest first. Empty: the model takes none, or they aren't known yet.
    var efforts: [EffortChoice]
    var effort: EffortChoice?
}

extension AppModel {
    func modelMenu(_ id: SessionID) -> ModelMenuContent {
        let effort = effortChoice(id)
        if isCodex(id) {
            let current = codexModel(id)
            let models = (codexCatalog?.models ?? []).map { ModelChoice(id: $0.id, name: $0.name, isCurrent: $0.id == current) }
            return ModelMenuContent(main: Array(models.prefix(3)), more: Array(models.dropFirst(3)),
                                    efforts: (codexCatalog?.model(current)?.efforts ?? []).map(EffortChoice.init(codex:)), effort: effort)
        }
        let chosen = chosenModel(id), catalog = modelCatalog(for: id)
        // Not chosen here: the family of the model the last reply came from.
        let family = chosen ?? currentModelName(id).lowercased()
        let main = Self.mainModels.map { m in
            // With the Account's list known, the CLI's own name ("Opus 5.5", ADR 0175).
            ModelChoice(id: m.alias, name: catalog?.entry(m.alias)?.displayName ?? m.name,
                        isCurrent: chosen == m.alias || (chosen == nil && family.hasPrefix(m.alias)))
        }
        let more = Self.moreModels.map { m in
            ModelChoice(id: m.name, name: m.name,
                        note: m.name == "default" ? defaultModelSummary(catalog) : m.summary.lowercased() == m.name ? nil : m.summary,
                        isCurrent: chosen == m.name || (chosen == nil && m.name == "default"))
        }
        return ModelMenuContent(main: main, more: more, efforts: EffortLevel.allCases.map(EffortChoice.init), effort: effort)
    }

    func effortChoice(_ id: SessionID) -> EffortChoice? {
        isCodex(id) ? codexEffort(id) : currentEffort(id).map(EffortChoice.init)
    }

    func pick(_ choice: ModelChoice, for id: SessionID) async {
        if isCodex(id) { pickForCodex(id) { $0.model = choice.id } } else { await pickModel(choice.id, for: id) }
    }

    func pick(_ effort: EffortChoice, for id: SessionID) async {
        if isCodex(id) { pickForCodex(id) { $0.effort = effort.id } } else if let level = effort.level { await setEffort(level, for: id) }
    }

    /// The agent can still be picked: before the first prompt, with another one set up on this Mac.
    func canPickHarness(_ id: SessionID) -> Bool { drafts[id] != nil && offersCodex }
}

/// The agent's logo, the model and its effort; the menu picks all three.
struct ModelMenuButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let menu = model.modelMenu(id)
        let harness: Harness = model.isCodex(id) ? .codex : .claudeCode
        Button { open.toggle() } label: {
            HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                if model.offersCodex || harness == .codex { HarnessIcon(harness: harness) }
                Text(model.currentModelName(id)).lineLimit(1)
                if let effort = menu.effort {
                    if let level = menu.efforts.firstIndex(where: { $0.id == effort.id }) {
                        EffortBars(count: menu.efforts.count, level: level)
                    }
                    Text(effort.name).foregroundStyle(.textTertiary).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(ControlPillStyle(on: open))
        .help(model.canPickHarness(id) ? "Agent, model and effort" : "Model and effort")
        .task(id: harness) { if harness == .codex { await model.readCachedCodexCatalog() } }
        .accessibilityLabel("\(harness.name), \(model.currentModelName(id)), \(menu.effort?.name ?? "default") effort")
        .popover(isPresented: $open, arrowEdge: .top) {
            ModelMenu(id: id) { open = false }.themedPresentation(theme)
        }
    }
}

/// The agents on a rail (only while one can be picked), the chosen one's models, and the effort as a track.
private struct ModelMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void
    @State private var more = false

    var body: some View {
        let menu = model.modelMenu(id)
        let harness: Harness = model.isCodex(id) ? .codex : .claudeCode
        HStack(alignment: .top, spacing: 0) {
            if model.canPickHarness(id) {
                VStack(spacing: theme.spacing.xs) {
                    ForEach(Harness.allCases) { h in
                        HarnessRailButton(harness: h, selected: h == harness) { model.setDraftHarness(h, for: id) }
                    }
                }
                .padding(theme.spacing.s)
                Hairline(axis: .vertical)
            }
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                caption(harness.name).padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                if menu.main.isEmpty {
                    Text("\(harness.name)’s models are listed here after its first message.").font(.ui(.callout)).foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.s)
                }
                ForEach(menu.main) { ModelRow(choice: $0, pick: pick) }
                if !menu.more.isEmpty { moreRow(menu) }
                if !menu.efforts.isEmpty {
                    Hairline().padding(.vertical, theme.spacing.xs)
                    EffortTrack(choices: menu.efforts, selected: menu.effort) { effort in Task { await model.pick(effort, for: id) } }
                        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                }
            }
            .padding(theme.spacing.s)
            .frame(width: 250)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: harness) { more = false }
    }

    /// Opens beside the menu, so the menu keeps its size. A model chosen there is named on the row.
    private func moreRow(_ menu: ModelMenuContent) -> some View {
        let current = menu.main.contains(where: \.isCurrent) ? nil : menu.more.first(where: \.isCurrent)
        return MenuRow(selected: more || current != nil) { more.toggle() } label: {
            Text("More models").foregroundStyle(.textSecondary)
            Spacer(minLength: theme.spacing.s)
            if let current { Text(current.name).foregroundStyle(.textSecondary).lineLimit(1) }
            Image(systemName: "chevron.right").font(.ui(size: theme.type.uiCaption, weight: .semibold)).foregroundStyle(.textSecondary)
        }
        .popover(isPresented: $more, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                ForEach(menu.more) { ModelRow(choice: $0, pick: pick) }
            }
            .padding(theme.spacing.s)
            .frame(width: menu.more.contains { $0.note != nil } ? 340 : 220)
            .themedPresentation(theme)
        }
    }

    private func pick(_ choice: ModelChoice) {
        more = false
        close()
        Task { await model.pick(choice, for: id) }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.textTertiary)  // raw: the design's 11.5 pt caption
    }
}

private struct ModelRow: View {
    @Environment(\.theme) private var theme
    let choice: ModelChoice
    let pick: (ModelChoice) -> Void

    var body: some View {
        MenuRow(selected: choice.isCurrent) { pick(choice) } label: {
            Text(choice.name).lineLimit(1)
            Spacer(minLength: theme.spacing.s)
            if let note = choice.note {
                Text(note).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary).lineLimit(1)
            }
            if choice.isCurrent { ChosenMark() }
        }
    }
}

private struct HarnessRailButton: View {
    @Environment(\.theme) private var theme
    let harness: Harness
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HarnessIcon(harness: harness, size: theme.type.ui + theme.spacing.xs)
                .frame(width: theme.controls.bar + theme.spacing.xs, height: theme.controls.bar + theme.spacing.xs)
                .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
                    .fill(Color.primary.opacity(selected ? Wash.on : hovering ? Wash.hover : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(harness.name). It can’t change after the first message.")
        .accessibilityLabel(harness.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The effort as a slim track with a stop per level: the chosen one filled, the ones below it tinted. Pointing at a stop
/// names it.
private struct EffortTrack: View {
    @Environment(\.theme) private var theme
    let choices: [EffortChoice]
    let selected: EffortChoice?
    let pick: (EffortChoice) -> Void
    @State private var hovered: EffortChoice.ID?
    private static let height: CGFloat = 20

    var body: some View {
        let level = choices.firstIndex { $0.id == selected?.id } ?? -1
        let pointed = choices.first { $0.id == hovered }
        let shape = RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack {
                Text("Effort").foregroundStyle(.textSecondary)
                Spacer()
                Text((pointed ?? selected)?.name ?? "Not set")
                    .fontWeight(.medium).foregroundStyle(pointed == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
            }
            .font(.ui(size: theme.type.uiSmall))
            HStack(spacing: 0) {
                ForEach(Array(choices.enumerated()), id: \.element.id) { i, choice in
                    Button { pick(choice) } label: {
                        Circle().fill(dot(i, level))
                            .frame(width: i == level ? 6 : 4, height: i == level ? 6 : 4)  // raw: the design's dots
                            .frame(maxWidth: .infinity).frame(height: Self.height)
                            .background { if i == level { shape.fill(theme.palette.accentColor) } }
                            .background { if hovered == choice.id, i != level { shape.fill(Color.primary.opacity(Wash.hover)) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in if inside { hovered = choice.id } else if hovered == choice.id { hovered = nil } }
                    .help(choice.summary.isEmpty ? choice.name : "\(choice.name): \(choice.summary)")
                    .accessibilityLabel("\(choice.name) effort")
                    .accessibilityAddTraits(i == level ? .isSelected : [])
                }
            }
            // The tint runs from the start to the chosen stop's end, under its fill, so their corners leave no gap.
            .background(alignment: .leading) {
                GeometryReader { g in
                    shape.fill(theme.palette.accentColor.opacity(0.35))
                        .frame(width: g.size.width * CGFloat(level + 1) / CGFloat(max(choices.count, 1)))
                }
            }
            .background(shape.fill(Color.primary.opacity(0.06)))
        }
    }

    private func dot(_ i: Int, _ level: Int) -> AnyShapeStyle {
        if i == level { return AnyShapeStyle(theme.palette.onAccentColor) }
        return i < level ? AnyShapeStyle(theme.palette.accentColor.mix(with: .white, by: 0.5)) : AnyShapeStyle(Color.primary.opacity(0.35))
    }
}

/// The effort in the button under the field: small rising bars, filled up to the chosen level.
private struct EffortBars: View {
    @Environment(\.theme) private var theme
    let count: Int
    let level: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i <= level ? AnyShapeStyle(theme.palette.accentColor) : AnyShapeStyle(Color.primary.opacity(0.2)))
                    .frame(width: 2.5, height: 3 + 7 * CGFloat(i) / CGFloat(max(count - 1, 1)))  // raw: 3 to 10 pt, a glyph's size
            }
        }
        .accessibilityHidden(true)
    }
}
