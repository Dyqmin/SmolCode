import Layouts
import SwiftUI

/// Asks before a rewind (ADR 0059), and while one waits for its prompt, says so at the end of the transcript
/// with Undo.
struct RewindConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.floatingInsets) private var insets
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .confirmationDialog("Rewind to before this message?", isPresented: Binding(
                get: { model.rewinds.request != nil }, set: { if !$0 { model.rewinds.request = nil } }),
                titleVisibility: .visible, presenting: model.rewinds.request) { r in
                if r.canRestoreCode {
                    Button("Rewind Conversation and Code") { Task { await model.rewinds.confirm(r, restoreCode: true) } }
                }
                Button("Rewind Conversation") { Task { await model.rewinds.confirm(r, restoreCode: false) } }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                let commands = model.runtimes[r.session]?.runningCommands.count ?? 0
                Text((r.canRestoreCode
                     ? "The conversation after it is set aside and the message goes back into the text box. “Code” also undoes the file changes Claude made since."
                     : "The conversation after it is set aside and the message goes back into the text box. Files stay as they are: "
                        + (model.driver(of: r.session).fileRestore != nil ? "this Session saved no checkpoint for that message." : "\(model.agentName(r.session)) doesn’t undo file changes."))
                     + (commands == 0 ? "" : commands == 1 ? " The command it left running is stopped." : " The \(commands) commands it left running are stopped."))
            }
            .overlay(alignment: .bottom) {
                if let id = model.selectedSessionID, model.pendingRewinds[id] != nil {
                    HStack(spacing: theme.spacing.m) {
                        Label("Rewound. Your next message continues from here.", systemImage: "arrow.counterclockwise")
                            .font(.ui(.callout))
                        Button("Undo") { model.rewinds.undo(id) }.buttonStyle(.wash)
                    }
                    .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s).padding(.vertical, theme.spacing.s)
                    .raisedPanel(theme)
                    .padding(.bottom, insets.bottom + theme.spacing.m)
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: "Undo rewind") { model.rewinds.undo(id) }
                }
            }
    }
}
