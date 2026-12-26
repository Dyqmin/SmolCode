import AppCore
import Foundation
import Runners
import SessionIndex
import SwiftUI

/// The mode, model and effort of Codex Sessions (ADR 0214): the same controls as Claude's (`SessionControls`), with Codex's
/// own values, sent with every turn.
struct CodexPicks: Codable, Equatable {
    var mode: SessionMode?
    var model: String?
    var effort: String?
}

/// An effort as the controls show it. Codex's come from its model list, and differ by model.
struct EffortChoice: Identifiable, Equatable {
    var id: String
    var name: String
    var summary: String
    /// Claude's level of the same name; nil for the ones only Codex has, all above Max.
    var level: EffortLevel?

    var glyph: String { (level ?? .max).glyph }

    init(_ level: EffortLevel) {
        (id, name, summary, self.level) = (level.rawValue, level.name, level.summary, level)
    }

    init(codex effort: CodexCatalog.Effort) {
        level = EffortLevel(rawValue: effort.id)
        (id, summary) = (effort.id, effort.summary)
        name = level?.name ?? effort.id.prefix(1).uppercased() + effort.id.dropFirst()
    }
}

extension SessionMode {
    /// Codex's modes; its Runner says what each one means.
    static let codex: [SessionMode] = [.manual, .auto, .bypass]

    var codexMode: CodexMode {
        switch self {
        case .auto: .auto
        case .bypass: .bypass
        case .manual, .acceptEdits, .plan: .manual
        }
    }

    /// Codex edits inside the folder without asking, also in Manual, unlike Claude: the line must say so (ADR 0213).
    var codexSummary: String {
        switch self {
        case .auto: "Edits files here and in temp folders without asking; Codex’s own reviewer decides on the rest"
        case .bypass: "Never asks, and has no sandbox — use with care"
        case .manual, .acceptEdits, .plan: "Edits files here and in temp folders without asking; asks you about the rest"
        }
    }
}

extension AppModel {
    // MARK: What a Session runs with

    /// Its own pick, else the last one for Codex. Never read from the file: a Bypass set elsewhere must not carry over here.
    func codexMode(_ id: SessionID) -> SessionMode { codexPicks[id]?.mode ?? newCodexPicks.mode ?? .manual }

    /// The one picked here, else the one its last turn ran with. Nil: Codex's config decides.
    private func codexModelToSend(_ id: SessionID) -> String? { codexPicks[id]?.model ?? codexRecord(id)?.model }

    /// The model it runs with, as far as it's known.
    func codexModel(_ id: SessionID) -> String? { codexModelToSend(id) ?? codexCatalog?.configModel }

    /// The effort, among those its model takes. Nil: not known.
    func codexEffort(_ id: SessionID) -> EffortChoice? {
        let wanted = codexPicks[id]?.effort ?? codexRecord(id)?.effort ?? codexCatalog?.configEffort
        guard let model = codexCatalog?.model(codexModel(id)), !model.efforts.isEmpty else {
            return wanted.map { EffortChoice(codex: .init(id: $0, summary: "")) }
        }
        return (model.efforts.first { $0.id == wanted } ?? model.efforts.first { $0.id == model.defaultEffort }).map(EffortChoice.init(codex:))
    }

    func codexTurnSettings(_ id: SessionID) -> CodexTurnSettings {
        let model = codexModelToSend(id)
        // Nothing picked and nothing run yet: Codex's own config, which may have changed since it was read here.
        let effort = model == nil && codexPicks[id]?.effort == nil ? nil : codexEffort(id)?.id
        return CodexTurnSettings(mode: codexMode(id).codexMode, model: model, effort: effort)
    }

    private func codexRecord(_ id: SessionID) -> SessionRecord? {
        guard drafts[id] == nil else { return nil }
        if let shown = selectedSession, shown.id == id.rawValue { return shown }
        return (try? store.session(id)) ?? nil
    }

    // MARK: Picking

    /// Picks for one Session, and for the next ones too. Bypass holds only for this one (ADR 0183).
    func pickForCodex(_ id: SessionID, _ change: (inout CodexPicks) -> Void) {
        var picks = codexPicks[id] ?? CodexPicks()
        change(&picks)
        codexPicks[id] = picks
        var last = newCodexPicks
        change(&last)
        if last.mode?.isKeptAsLastPick == false { last.mode = newCodexPicks.mode }
        defaults.set(try? JSONEncoder().encode(last), forKey: "newCodexPicks")
    }

    var newCodexPicks: CodexPicks {
        defaults.data(forKey: "newCodexPicks").flatMap { try? JSONDecoder().decode(CodexPicks.self, from: $0) } ?? CodexPicks()
    }

    static func storedCodexPicks(in d: UserDefaults) -> [SessionID: CodexPicks] {
        let all = d.data(forKey: "codexPicks").flatMap { try? JSONDecoder().decode([String: CodexPicks].self, from: $0) } ?? [:]
        return Dictionary(uniqueKeysWithValues: all.map { (SessionID($0.key), $0.value) })
    }

    // MARK: Models

    func storeCodexCatalog(_ catalog: CodexCatalog) {
        guard catalog != codexCatalog, !catalog.models.isEmpty else { return }
        codexCatalog = catalog
        defaults.set(try? JSONEncoder().encode(catalog), forKey: "codexCatalog")
    }

    /// Before Codex has run here, the list is the copy Codex keeps itself. Starts nothing.
    func readCachedCodexCatalog() async {
        guard codexCatalog == nil, let home = paths.codexHome else { return }
        let cached = await Task.detached(priority: .userInitiated) { CodexCatalog.cached(in: home) }.value
        if codexCatalog == nil { codexCatalog = cached }
    }
}

/// Codex's models and the chosen one's efforts.
struct CodexModelPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void
    @State private var more = false
    private static let shown = 3

    var body: some View {
        let models = model.codexCatalog?.models ?? []
        let current = model.codexModel(id)
        let effort = model.codexEffort(id)
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            if models.isEmpty {
                Text("Codex’s models are listed here after its first message.").font(.ui(.callout)).foregroundStyle(.textSecondary)
                    .padding(theme.spacing.m)
            }
            rows(models.prefix(Self.shown), current)
            if models.count > Self.shown {
                MenuRow { more.toggle() } label: {
                    Text("More models").foregroundStyle(.textSecondary)
                    Spacer()
                    Image(systemName: more ? "chevron.down" : "chevron.right").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                        .foregroundStyle(.textSecondary)
                }
                if more {
                    // As tall as its rows, up to six: a popover that opens with it would give a scroll view no height.
                    ScrollView { VStack(spacing: 0) { rows(models.dropFirst(Self.shown), current) } }
                        .frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let efforts = model.codexCatalog?.model(current)?.efforts, !efforts.isEmpty {
                Hairline().padding(.horizontal, theme.spacing.xs).padding(.vertical, theme.spacing.s)
                Text("Effort").font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.textTertiary)  // raw: 11.5 pt caption
                    .padding(.horizontal, theme.spacing.m)
                EffortSegments(choices: efforts.map(EffortChoice.init(codex:)), selected: effort?.id) { pick in
                    model.pickForCodex(id) { $0.effort = pick.id }
                }
                .padding(.horizontal, theme.spacing.xs)
                Text([effort?.summary, "applies from the next turn"].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                    .font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary)  // raw: 11.5 pt
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.xs)
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 430)
        // The chosen one is never hidden under "More models".
        .onChange(of: models, initial: true) { more = more || models.dropFirst(Self.shown).contains { $0.id == current } }
    }

    private func rows(_ models: ArraySlice<CodexCatalog.Model>, _ current: String?) -> some View {
        ForEach(models) { m in
            MenuRow(selected: m.id == current) {
                close()
                model.pickForCodex(id) { $0.model = m.id }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.name)
                    Text(m.summary).font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary).lineLimit(1)  // raw: 11.5 pt
                }
                Spacer(minLength: theme.spacing.s)
                if m.id == current { ChosenMark() }
            }
        }
    }
}
