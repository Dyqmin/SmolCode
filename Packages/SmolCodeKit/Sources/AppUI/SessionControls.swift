import AppCore
import Layouts
import ReadModel
import Runners
import SessionIndex
import SwiftUI

// The controls under the composer (ADR 0103): permission mode, model and effort, and the context bar.
// Each change applies to the running process over the control channel, else at the next start as a flag.

/// A permission mode as the mode menu offers it. `cli` is what `set_permission_mode` takes and the JSONL
/// records (`default` for Manual); `flag` is what `--permission-mode` takes.
enum SessionMode: String, CaseIterable, Identifiable, Codable {
    case auto, manual, acceptEdits, plan, bypass

    /// Whether picking it makes it the start of other Sessions too (ADR 0156): not Plan, which is picked for a task,
    /// nor Bypass, which holds only for the Session it was picked in (ADR 0183).
    var isKeptAsLastPick: Bool { self != .plan && self != .bypass }

    var id: String { rawValue }

    var cli: String {
        switch self {
        case .auto: "auto"
        case .manual: "default"
        case .acceptEdits: "acceptEdits"
        case .plan: "plan"
        case .bypass: "bypassPermissions"
        }
    }

    var flag: String { self == .manual ? "manual" : cli }

    init?(cli: String) {
        switch cli {
        case "auto": self = .auto
        case "default", "manual": self = .manual
        case "acceptEdits": self = .acceptEdits
        case "plan": self = .plan
        case "bypassPermissions": self = .bypass
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .auto: "Auto"
        case .manual: "Manual"
        case .acceptEdits: "Accept edits"
        case .plan: "Plan"
        case .bypass: "Bypass permissions"
        }
    }

    var summary: String {
        switch self {
        case .auto: "Claude handles permission decisions"
        case .manual: "Always ask before making changes"
        case .acceptEdits: "Automatically accept all file edits"
        case .plan: "Create a plan before making changes"
        case .bypass: "Accepts all permissions — use with care"
        }
    }

    /// Plan blue, Accept edits green, Bypass red; the others neutral.
    var tint: KeyPath<Palette, String>? {
        switch self {
        case .plan: \.link
        case .acceptEdits: \.added
        case .bypass: \.removed
        case .auto, .manual: nil
        }
    }
}

/// The CLI's effort levels (`--effort`, cli-facts "Effort").
enum EffortLevel: String, CaseIterable, Identifiable {
    case low, medium, high, xhigh, max

    var id: String { rawValue }
    var name: String { self == .xhigh ? "XHigh" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var glyph: String {
        switch self {
        case .low: "⇣"
        case .medium: "•"
        case .high: "⇡"
        case .xhigh: "⇡⇡"
        case .max: "⇈"
        }
    }

    var summary: String {
        switch self {
        case .low: "Quick answers, minimal thinking"
        case .medium: "Thinks when it helps"
        case .high: "Thinks through most steps"
        case .xhigh: "Thinks longer on hard steps"
        case .max: "Deepest reasoning, slowest"
        }
    }
}

extension AppModel {
    /// The models the model menu offers first (aliases: the CLI resolves them to the latest of each family).
    static let mainModels: [(alias: String, name: String, summary: String)] = [
        ("opus", "Opus", "Most capable for complex work"),
        ("sonnet", "Sonnet", "Most efficient for everyday tasks"),
        ("haiku", "Haiku", "Fastest for quick answers"),
    ]

    /// The rest of `/model`'s list, under "More models".
    static var moreModels: [(name: String, summary: String)] {
        modelChoices.filter { c in !mainModels.contains { $0.alias == c.name } }
    }

    // MARK: Mode

    /// The Session's permission mode: what the CLI reports while its process runs, else the mode wanted for the
    /// next start, else the one picked last in any Session (ADR 0156), else the last one its JSONL records. Nil: unknown (the CLI's default applies).
    func currentMode(_ id: SessionID) -> SessionMode? {
        if isCodex(id) { return codexMode(id) }
        if let rt = runtimes[id], rt.runner.isProcessRunning, let mode = rt.permissionMode { return SessionMode(cli: mode) }
        if planModeWanted.contains(id) { return .plan }
        if let wanted = modeWanted[id] { return wanted }
        // No mode of its own: it starts in the one picked last (ADR 0156), so that's what it shows.
        if let last = newSessionMode { return last }
        guard id == selectedSessionID, let recorded = selectedSession?.permissionMode else { return nil }
        return SessionMode(cli: recorded)
    }

    /// Picks a mode: over the control channel while the process runs, else as `--permission-mode` at the next
    /// start. Plan goes through plan mode's own path (ADR 0072).
    func setMode(_ mode: SessionMode, for id: SessionID) async {
        if isCodex(id) { pickForCodex(id) { $0.mode = mode }; return }
        if mode == .plan { await setPlanMode(true, for: id); return }
        if planModeWanted.contains(id) || currentMode(id) == .plan { modeBeforePlan[id] = mode.cli; await setPlanMode(false, for: id) }
        modeWanted[id] = mode
        if mode.isKeptAsLastPick { defaults.set(mode.rawValue, forKey: "newSessionMode") }
        guard let rt = runtimes[id], rt.runner.isProcessRunning, rt.permissionMode != mode.cli else { return }
        do { try await rt.claude?.setPermissionMode(mode.cli) } catch {
            processStatus = "Couldn't switch to \(mode.name): \(error)"
        }
    }

    /// The modes the Session's agent has, in the menu's order.
    func modes(for id: SessionID) -> [SessionMode] { isCodex(id) ? SessionMode.codex : SessionMode.allCases }

    /// ⇧⇥: the next mode in the menu's order, without Bypass (ADR 0183); from Bypass, the first one.
    func cycleMode(for id: SessionID) async {
        let all = modes(for: id).filter { $0 != .bypass }
        let next = currentMode(id).flatMap { all.firstIndex(of: $0) }.map { all[($0 + 1) % all.count] } ?? .auto
        await setMode(next, for: id)
    }

    // MARK: Effort

    /// The effort chosen for a Session, kept across restarts (`apply_flag_settings` lasts for the process).
    func sessionEffort(_ id: SessionID) -> EffortLevel? {
        ((defaults.dictionary(forKey: "sessionEfforts") as? [String: String])?[id.rawValue]).flatMap(EffortLevel.init)
    }

    func storeSessionEffort(_ level: EffortLevel, for id: SessionID) {
        var all = (defaults.dictionary(forKey: "sessionEfforts") as? [String: String]) ?? [:]
        all[id.rawValue] = level.rawValue
        defaults.set(all, forKey: "sessionEfforts")
        effortVersion += 1
    }

    /// The chosen effort, else the one picked last in any Session, else the one the last reply ran at. Nil: the CLI's default.
    func currentEffort(_ id: SessionID) -> EffortLevel? {
        _ = effortVersion
        if let chosen = sessionEffort(id) { return chosen }
        if let last = newSessionEffort { return last }  // what it starts with (ADR 0156)
        guard id == selectedSessionID else { return nil }
        return selectedSession?.effort.flatMap(EffortLevel.init)
    }

    func setEffort(_ level: EffortLevel, for id: SessionID) async {
        storeSessionEffort(level, for: id)
        defaults.set(level.rawValue, forKey: "newSessionEffort")
        guard let rt = runtimes[id], rt.runner.isProcessRunning else { return }
        do { try await rt.claude?.setEffort(level.rawValue) } catch {
            processStatus = "Couldn't set the effort: \(error)"
        }
    }

    // MARK: Model

    /// The model shown under the field, always with its version and never "Default" (ADR 0175): the chosen one (a
    /// draft's, or `/model`'s; none is `default`) as the Account's model list resolves it, else the last reply's.
    func currentModelName(_ id: SessionID) -> String {
        if isCodex(id) {
            let model = codexModel(id)
            return codexCatalog?.model(model)?.name ?? model ?? "Model"  // never "Default" (ADR 0175)
        }
        var reply: String?
        if drafts[id] == nil, id == selectedSessionID, let raw = selectedSession?.model, !raw.isEmpty, raw != "<synthetic>" {
            reply = raw
        }
        return ModelName.label(chosen: chosenModel(id), catalog: modelCatalog(for: id), lastReply: reply)
    }

    /// "More models"' line for `default`: which model that is, once the Account's list is known.
    func defaultModelSummary(_ catalog: ModelCatalog?) -> String {
        guard let catalog else { return "The account's default model" }
        let name = ModelName.label(chosen: nil, catalog: catalog, lastReply: nil)
        return (catalog.settingsModel == nil ? "The plan's default: " : "Your settings' model: ") + name
    }

    /// The model list of the Session's Account, once any of its headless processes has started.
    func modelCatalog(for id: SessionID) -> ModelCatalog? {
        modelCatalogs[account(of: id).id ?? AccountRecord.defaultID]
    }

    func readModelCatalogAtStart(_ id: SessionID) async {
        guard let runner = runtimes[id]?.claude, runner.isProcessRunning,
              let catalog = try? await runner.modelCatalog() else { return }
        let account = account(of: id).id ?? AccountRecord.defaultID
        guard modelCatalogs[account] != catalog else { return }
        modelCatalogs[account] = catalog
        let stored = Dictionary(uniqueKeysWithValues: modelCatalogs.compactMap { key, value in
            (try? JSONEncoder().encode(value)).map { (String(key), $0) } })
        defaults.set(stored, forKey: "modelCatalogs")
    }

    static func storedModelCatalogs(in d: UserDefaults) -> [Int64: ModelCatalog] {
        (d.dictionary(forKey: "modelCatalogs") ?? [:]).reduce(into: [:]) { all, e in
            if let id = Int64(e.key), let data = e.value as? Data,
               let catalog = try? JSONDecoder().decode(ModelCatalog.self, from: data) { all[id] = catalog }
        }
    }

    /// The alias or name the Session was set to (nil: not chosen here).
    func chosenModel(_ id: SessionID) -> String? {
        drafts[id] != nil ? drafts[id]?.model : sessionModel(id)
    }

    func pickModel(_ name: String, for id: SessionID) async {
        if drafts[id] != nil { setDraftModel(name, for: id); return }
        await switchModel(to: name)
    }

    /// `--permission-mode`, `--effort` and the bypass option for each spawn (ADRs 0072, 0103). Bypass can only
    /// be switched to in a process launched with `--allow-dangerously-skip-permissions` (cli-facts); the flag by
    /// itself bypasses nothing.
    func modeAndEffortArguments(for id: SessionID) -> [String] {
        var args = ["--allow-dangerously-skip-permissions"]
        if planModeWanted.contains(id) { args += ["--permission-mode", "plan"] }
        else if let mode = modeWanted[id] ?? newSessionMode { args += ["--permission-mode", mode.flag] }
        // A Session with no effort or mode of its own starts with the ones picked last (ADR 0156).
        if let effort = sessionEffort(id) ?? newSessionEffort { args += ["--effort", effort.rawValue] }
        return args
    }

    /// The terminal's mode and effort (ADR 0165): it starts in the mode the menu shows, and gets the bypass
    /// option only in Bypass. The TUI shows a Bypass warning dialog whenever the option is passed, and its mode
    /// is switched in the TUI (⇧⇥), not over a control channel, so nothing else needs it.
    func terminalModeAndEffortArguments(for id: SessionID) -> [String] {
        var args: [String] = []
        if let mode = currentMode(id) {
            if mode == .bypass { args += ["--allow-dangerously-skip-permissions"] }
            args += ["--permission-mode", mode.flag]
        }
        if let effort = sessionEffort(id) ?? newSessionEffort { args += ["--effort", effort.rawValue] }
        return args
    }
}

// MARK: Views

/// The row under the composer's field: mode, model and effort on the left, context on the right.
struct ComposerControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            ModeMenuButton(id: id)
            ModelEffortButton(id: id)
            Spacer(minLength: theme.spacing.s)
            ContextBar()
        }
        .padding(.horizontal, theme.spacing.xs)
    }
}

/// A quiet pill under the field; filled while its popover is open, tinted when the mode has a color.
struct ControlPillStyle: ButtonStyle {
    var on = false
    var tint: KeyPath<Palette, String>?

    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration, on: on, tint: tint) }

    private struct PillBody: View {
        let configuration: Configuration
        let on: Bool
        let tint: KeyPath<Palette, String>?
        @Environment(\.theme) private var theme
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.ui(size: theme.type.uiSmall + 0.5))  // raw: the design's 12.5 pt chips
                .foregroundStyle(tint.map { AnyShapeStyle(theme.textOnOwnWash($0, opacity: Self.wash(on || hovering))) }
                                 ?? (on || hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary)))
                .padding(.horizontal, theme.spacing.m)
                .frame(height: theme.controls.bar - 6)  // raw: the 26 pt pills under the field
                .background(Capsule(style: .continuous).fill(fill))
                .contentShape(Capsule(style: .continuous))
                .onHover { hovering = $0 }
        }

        private static func wash(_ lit: Bool) -> Double { lit ? 0.2 : 0.13 }

        private var fill: Color {
            if let tint { return theme.palette.color(tint).opacity(Self.wash(on || hovering)) }
            return Color.primary.opacity(configuration.isPressed ? Wash.pressed : on ? Wash.on : hovering ? Wash.hover : 0)
        }
    }
}

/// The permission mode, with its menu (1–5 pick, ⇧⇥ cycles from the field).
struct ModeMenuButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let mode = model.currentMode(id)
        Button { open.toggle() } label: {
            HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                Text(mode?.name ?? "Default mode")
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(ControlPillStyle(on: open, tint: mode?.tint))
        .help("Permission mode (⇧⇥ cycles)")
        .accessibilityLabel("Permission mode: \(mode?.name ?? "default")")
        .popover(isPresented: $open, arrowEdge: .top) {
            ModeMenu(id: id) { open = false }.themedPresentation(theme)
        }
    }
}

private struct ModeMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void

    var body: some View {
        let current = model.currentMode(id)
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            HStack {
                Text("Mode")
                Spacer()
                Text("⇧⇥ to cycle").fontWeight(.regular)
            }
            .font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.textTertiary)  // raw: the design's 11.5 pt caption
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            ForEach(Array(model.modes(for: id).enumerated()), id: \.element) { i, mode in
                MenuRow(selected: mode == current) {
                    close()
                    Task { await model.setMode(mode, for: id) }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.name).foregroundStyle(mode.tint.map { AnyShapeStyle(theme.palette.color($0)) } ?? AnyShapeStyle(.primary))
                        Text(model.isCodex(id) ? mode.codexSummary : mode.summary)
                            .font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary)  // raw: 11.5 pt
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, model.isCodex(id) ? theme.spacing.xs : 0)  // two lines, taller than the row
                    Spacer(minLength: theme.spacing.s)
                    if mode == current { ChosenMark() }
                    KeyCap("\(i + 1)")
                }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            if model.isCodex(id) {  // Codex can't change a running turn's permissions (codex-facts)
                Text("Applies from the next turn").font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textTertiary)  // raw: 11.5 pt
                    .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            }
        }
        .padding(theme.spacing.s)
        .frame(width: model.isCodex(id) ? 380 : 320)
    }
}

/// The model and the effort glyph; the popover picks both.
struct ModelEffortButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let effort = model.isCodex(id) ? model.codexEffort(id) : model.currentEffort(id).map(EffortChoice.init)
        Button { open.toggle() } label: {
            HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                Text(model.currentModelName(id)).lineLimit(1)
                if let effort {
                    Text(effort.glyph).foregroundStyle(EffortGlyph.color(effort.level ?? .max, theme))
                }
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(ControlPillStyle(on: open))
        .help("Model and effort")
        .task(id: model.isCodex(id)) { if model.isCodex(id) { await model.readCachedCodexCatalog() } }
        .accessibilityLabel("\(model.currentModelName(id)), \(effort?.name ?? "default") effort")
        .popover(isPresented: $open, arrowEdge: .top) {
            Group {
                if model.isCodex(id) { CodexModelPopover(id: id) { open = false } } else { ModelEffortPopover(id: id) { open = false } }
            }
            .themedPresentation(theme)
        }
    }
}

enum EffortGlyph {
    /// Low blue, Medium neutral, High amber, XHigh and Max orange-red.
    @MainActor static func color(_ e: EffortLevel, _ theme: Theme) -> Color {
        switch e {
        case .low: theme.palette.color(\.link)
        case .medium: theme.textColor(.secondary)
        case .high: theme.palette.color(\.needsYou)
        case .xhigh, .max: theme.palette.color(\.removed).mix(with: theme.palette.color(\.needsYou), by: 0.35)
        }
    }
}

private struct ModelEffortPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void
    @State private var more = false

    var body: some View {
        let chosen = model.chosenModel(id)
        let effort = model.currentEffort(id)
        let catalog = model.modelCatalog(for: id)
        // Not chosen here: the family of the model the last reply came from.
        let family = chosen ?? model.currentModelName(id).lowercased()
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            ForEach(AppModel.mainModels, id: \.alias) { m in
                let current = chosen == m.alias || (chosen == nil && family.hasPrefix(m.alias))
                // With the Account's list known, the CLI's own name and line ("Opus 5.5", ADR 0175).
                let known = catalog?.entry(m.alias)
                MenuRow(selected: current) {
                    close()
                    Task { await model.pickModel(m.alias, for: id) }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(known?.displayName ?? m.name)
                        Text(known?.description ?? m.summary).font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary)  // raw: 11.5 pt
                    }
                    Spacer(minLength: theme.spacing.s)
                    if current { ChosenMark() }
                }
            }
            MenuRow { more.toggle() } label: {
                Text("More models").foregroundStyle(.textSecondary)
                Spacer()
                Image(systemName: more ? "chevron.down" : "chevron.right").font(.ui(size: theme.type.uiCaption, weight: .semibold))
                    .foregroundStyle(.textSecondary)
            }
            if more {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(AppModel.moreModels, id: \.name) { m in
                            MenuRow(selected: chosen == m.name || (chosen == nil && m.name == "default")) {
                                close()
                                Task { await model.pickModel(m.name, for: id) }
                            } label: {
                                Text(m.name)
                                Spacer(minLength: theme.spacing.s)
                                Text(m.name == "default" ? model.defaultModelSummary(catalog) : m.summary)
                                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary).lineLimit(1)
                            }
                        }
                    }
                    .padding(.leading, theme.spacing.s)
                }
                .frame(maxHeight: 150)
            }
            Hairline().padding(.horizontal, theme.spacing.xs).padding(.vertical, theme.spacing.s)
            Text("Effort").font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.textTertiary)  // raw: 11.5 pt caption
                .padding(.horizontal, theme.spacing.m)
            EffortSegments(choices: EffortLevel.allCases.map(EffortChoice.init), selected: effort?.rawValue) { choice in
                if let level = choice.level { Task { await model.setEffort(level, for: id) } }
            }
                .padding(.horizontal, theme.spacing.xs)
            Text((effort?.summary ?? "The CLI's default effort") + " · applies from your next message")
                .font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary)  // raw: 11.5 pt
                .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.xs)
        }
        .padding(theme.spacing.s)
        .frame(width: 360)
    }
}

/// The effort levels as one segmented capsule; the chosen one filled.
struct EffortSegments: View {
    @Environment(\.theme) private var theme
    let choices: [EffortChoice]
    let selected: EffortChoice.ID?
    let pick: (EffortChoice) -> Void

    var body: some View {
        HStack(spacing: theme.spacing.xxs) {
            ForEach(choices) { choice in
                let on = choice.id == selected
                Button { pick(choice) } label: {
                    HStack(spacing: theme.spacing.xxs) {
                        // More than Claude's five: the names alone fill the row.
                        if choices.count <= EffortLevel.allCases.count {
                            Text(choice.glyph).foregroundStyle(on ? AnyShapeStyle(theme.palette.onAccentColor)
                                                               : AnyShapeStyle(EffortGlyph.color(choice.level ?? .max, theme)))
                        }
                        Text(choice.name).fixedSize()
                    }
                    .font(.ui(size: theme.type.uiSmall, weight: on ? .medium : .regular))
                    .foregroundStyle(on ? AnyShapeStyle(theme.palette.onAccentColor) : AnyShapeStyle(.textSecondary))
                    .frame(maxWidth: .infinity).frame(height: theme.controls.bar - 2)  // raw: inside the capsule's inset
                    .background(Capsule(style: .continuous).fill(on ? AnyShapeStyle(theme.palette.accentColor) : AnyShapeStyle(Color.clear)))
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(theme.spacing.xxs + 1)  // raw: the design's 3 pt inset
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

/// "Context ▬▬── 31% (1M)" on the right under the field; a click opens the breakdown (ADR 0058).
struct ContextBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let usage = model.contextUsage {
            Button { Task { await model.showContextReport() } } label: {
                HStack(spacing: theme.spacing.s + theme.spacing.xxs) {
                    Text("Context")
                    UsageBar(fraction: usage.fraction,
                             marks: usage.compactions.map { Double($0) / Double(max(usage.window, 1)) }, width: 72)
                    HStack(spacing: theme.spacing.xs) {
                        Text(usage.fraction.formatted(.percent.precision(.fractionLength(0)))).fontWeight(.medium)
                            .foregroundStyle(.primary)
                        Text("(\(ContextMeterBar.compact(usage.window).uppercased()))")
                    }
                    .monospacedDigit()
                }
                .font(.ui(size: theme.type.uiSmall))
                .foregroundStyle(.textTertiary)
                .padding(.horizontal, theme.spacing.s)
                .frame(height: theme.controls.bar - 6)  // raw: as tall as the pills
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ContextMeterBar.help(usage) + ". Click for the breakdown.")
            .accessibilityLabel("Context used: \(Int((usage.fraction * 100).rounded())) percent")
        }
    }
}
