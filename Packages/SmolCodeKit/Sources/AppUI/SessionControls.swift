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
}

/// The controls, whichever the Session's harness: its driver answers (ADR 0222).
extension AppModel {
    func modes(for id: SessionID) -> [SessionMode] { driver(of: id).modes }
    func currentMode(_ id: SessionID) -> SessionMode? { driver(of: id).mode(of: id) }
    func setMode(_ mode: SessionMode, for id: SessionID) async { await driver(of: id).pickMode(mode, for: id) }

    /// ⇧⇥: the next mode in the menu's order, without Bypass (ADR 0183); from Bypass, the first one.
    func cycleMode(for id: SessionID) async {
        let all = modes(for: id).filter { $0 != .bypass }
        let next = currentMode(id).flatMap { all.firstIndex(of: $0) }.map { all[($0 + 1) % all.count] } ?? .auto
        await setMode(next, for: id)
    }

    func modelMenu(_ id: SessionID) -> ModelMenuContent { driver(of: id).modelMenu(id) }
    func currentModelName(_ id: SessionID) -> String { driver(of: id).modelName(of: id) }
    func pick(_ choice: ModelChoice, for id: SessionID) async { await driver(of: id).pickModel(choice.id, for: id) }
    func pick(_ effort: EffortChoice, for id: SessionID) async { await driver(of: id).pickEffort(effort, for: id) }

    /// The model Picker's choice, for the selected Session.
    func switchModel(to name: String) async {
        guard let id = selectedSessionID else { return }
        await driver(of: id).pickModel(name, for: id)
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
            ModelMenuButton(id: id)
            GoalButton(id: id)
            RunningCommandsButton(id: id)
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
                        Text(model.driver(of: id).summary(of: mode))
                            .font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textSecondary)  // raw: 11.5 pt
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, model.driver(of: id).hasLongModeSummaries ? theme.spacing.xs : 0)  // two lines, taller than the row
                    Spacer(minLength: theme.spacing.s)
                    if mode == current { ChosenMark() }
                    KeyCap("\(i + 1)")
                }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            if !model.has(.changesModeDuringTurn, id) {
                Text("Applies from the next turn").font(.ui(size: theme.type.uiCaption + 0.5)).foregroundStyle(.textTertiary)  // raw: 11.5 pt
                    .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            }
        }
        .padding(theme.spacing.s)
        .frame(width: model.driver(of: id).hasLongModeSummaries ? 380 : 320)
    }
}

/// "Context ▬▬── 31% (1M)" on the right under the field; a click opens the breakdown (ADR 0058), if the harness has one.
struct ContextBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let usage = model.contextUsage, let id = model.selectedSessionID {
            let label = "Context used: \(Int((usage.fraction * 100).rounded())) percent"
            if model.hasContextReport(id) {
                Button { Task { await model.showContextReport() } } label: { bar(usage) }
                    .buttonStyle(.plain)
                    .help(ContextMeterBar.help(usage) + ". Click for the breakdown.")
                    .accessibilityLabel(label)
            } else {
                bar(usage)
                    .help(ContextMeterBar.help(usage))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
            }
        }
    }

    private func bar(_ usage: ContextUsage) -> some View {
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
}
