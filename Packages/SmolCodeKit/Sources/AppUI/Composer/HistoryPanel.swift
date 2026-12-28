import Layouts
import SwiftUI

/// Prompt history (ADRs 0093, 0101): the search field with the scope (this folder or all folders, ⇥) beside it,
/// over the Picker. Return puts the prompt in the composer.
struct HistoryPanel: View {
    @Environment(\.theme) private var theme
    @Bindable var model: PickerModel
    @Binding var allProjects: Bool
    let project: String?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PickerView(model: model, onClose: close, accessory: AnyView(scope))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("Return puts it in the composer · ⇥ switches scope · Esc closes")
                .font(.ui(.caption2)).foregroundStyle(.textTertiary).padding(.bottom, theme.spacing.s)
        }
        .onAppear { if project == nil { allProjects = true } }
    }

    private var scope: some View {
        Button { allProjects.toggle() } label: {
            HStack(spacing: theme.spacing.s) {
                Text(allProjects ? "All folders" : project ?? "This folder").lineLimit(1)
                KeyCap("⇥")
            }
            .font(.ui(size: theme.type.uiSmall))
        }
        .buttonStyle(.chrome)
        .disabled(project == nil)
        .help("Switch between this folder's prompts and all (⇥)")
        .onChange(of: allProjects) { model.refresh() }
    }
}
