import AppCore
import Layouts
import SwiftUI

/// The jump bar in the top bar: `Workspace › Section › Session`, then the Session's state, on one line.
/// Every segment opens the one Picker (⌃1, ⌃2, ⌃3); the Workspace segment carries the count of Sessions
/// that need you in other Workspaces (requirements, Workspaces).
struct BreadcrumbView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: theme.spacing.xxs) {
                Segment(title: model.currentWorkspace?.name ?? "Workspaces", symbol: nil,
                        badge: model.needsYouElsewhere, help: "Switch Workspace (⌃1, ⇧⌘O)") {
                    model.showWorkspaceSwitcher = true
                }
                .popover(isPresented: $model.showWorkspaceSwitcher, arrowEdge: .bottom) {
                    WorkspaceSwitcher(close: { model.showWorkspaceSwitcher = false }, edit: { model.workspaceEditor = $0 })
                }
                if model.selectedSessionID != nil {
                    chevron
                    let draftSection = model.selectedSessionID.flatMap(model.draftSectionName)
                    Segment(title: model.selectedSection?.record.name ?? draftSection ?? "Unsorted",
                            symbol: model.selectedSection == nil && draftSection == nil ? "tray" : nil, help: "Jump to a Section (⌃2)") {
                        model.breadcrumbPicker = .section
                    }
                    .popover(isPresented: binding(.section), arrowEdge: .bottom) {
                        BreadcrumbPicker(placeholder: "Jump to Section", source: { model.sectionPickerEntries() }) { entry in
                            model.breadcrumbPicker = nil
                            if let id = Int64(entry.id) { model.chooseSection(id) }
                        } close: { model.breadcrumbPicker = nil }
                    }
                    chevron
                    Segment(title: model.selectedSession?.displayName ?? "New Session", symbol: nil, bold: true,
                            help: "Jump to a Session in this Section (⌃3)") {
                        model.breadcrumbPicker = .session
                    }
                    .popover(isPresented: binding(.session), arrowEdge: .bottom) {
                        BreadcrumbPicker(placeholder: "Jump to Session", source: { model.sessionPickerEntries() }) { entry in
                            model.breadcrumbPicker = nil
                            model.select(SessionID(entry.id))
                        } close: { model.breadcrumbPicker = nil }
                    }
                }
                if let id = model.selectedSessionID {
                    Text(subtitle(id)).font(.system(size: theme.type.uiSmall)).foregroundStyle(.tertiary).lineLimit(1)
                        .padding(.leading, theme.spacing.s)
                        .layoutPriority(-1)  // the names keep their room; the state truncates first
                }
        }
        .font(.system(size: theme.type.ui))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Jump bar")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func binding(_ segment: BreadcrumbSegment) -> Binding<Bool> {
        Binding(get: { model.breadcrumbPicker == segment }, set: { if !$0 { model.breadcrumbPicker = nil } })
    }

    private func subtitle(_ id: SessionID) -> String {
        let record = model.selectedSession
        var parts = [model.attention(of: id).label]
        if let branch = record?.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        if let billing = BillingPath.phrase(record?.entrypointsSeen) { parts.append(billing) }
        return parts.joined(separator: " · ")
    }
}

/// One clickable segment: a plain label with a hover wash, like Xcode's jump bar.
private struct Segment: View {
    @Environment(\.theme) private var theme
    let title: String
    let symbol: String?
    var badge = 0
    var bold = false
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.spacing.xs) {
                if let symbol { Image(systemName: symbol).font(.system(size: theme.type.uiCaption)).foregroundStyle(.tertiary) }
                Text(title).fontWeight(bold ? .medium : .regular).foregroundStyle(bold ? .primary : .secondary)
                    .lineLimit(1).truncationMode(.tail)
                if badge > 0 {
                    Text("\(badge)").font(.caption2.bold()).monospacedDigit()
                        .padding(.horizontal, theme.spacing.xs).padding(.vertical, 1)
                        .background(ThemeColor.needsYou.color, in: Capsule(style: .continuous))
                        .foregroundStyle(.white)
                        .accessibilityLabel("\(badge) need you in other Workspaces")
                }
            }
            .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
            .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The Picker in a popover, for the Section and Session segments.
private struct BreadcrumbPicker: View {
    let placeholder: String
    let source: @MainActor () -> [PickerEntry]
    let choose: @MainActor (PickerEntry) -> Void
    let close: () -> Void
    @State private var picker: PickerModel?

    var body: some View {
        Group { if let picker { PickerView(model: picker, onClose: close).frame(width: 380, height: 320) } }
            .onAppear {
                picker = PickerModel(placeholder: placeholder, source: source, recency: { [:] }, onChoose: choose)
            }
    }
}
