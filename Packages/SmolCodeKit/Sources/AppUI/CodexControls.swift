import AppCore
import Foundation
import Runners
import SessionIndex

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
    func codexModelToSend(_ id: SessionID) -> String? { codexPicks[id]?.model ?? codexRecord(id)?.model }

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

    /// Whether an effort is one its model takes, at or below the Session's own: what the agent may pick for a child (ADR 0216).
    func codexEffort(_ effort: String, isWithin id: SessionID) -> Bool {
        let offered = codexCatalog?.model(codexModel(id))?.efforts.map(\.id) ?? []
        guard let own = codexEffort(id).flatMap({ offered.firstIndex(of: $0.id) }), let asked = offered.firstIndex(of: effort) else { return false }
        return asked <= own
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
