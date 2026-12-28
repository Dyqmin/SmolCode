import Dictation
import Layouts
import SwiftUI

/// The composer's mic (ADR 0062), left of Send. Click to start and click again to stop, or hold it while
/// speaking and let go. The text lands in the composer, never sent by itself.
struct MicButton: View {
    @Environment(\.theme) private var theme
    let dictation: DictationModel
    @State private var pressedAt: Date?
    @State private var hovering = false

    var body: some View {
        ZStack {
            switch dictation.phase {
            case .idle:
                Image(systemName: "mic")
            case .recording:
                Image(systemName: "mic.fill").foregroundStyle(.red)
                    .background(Circle().fill(Color.red.opacity(0.18)).scaleEffect(1 + CGFloat(dictation.level) * 0.9))
            case .transcribing:
                ProgressView().controlSize(.small)
            case .downloading(let p):
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
            }
        }
        .frame(width: theme.controls.composerSend - 2, height: theme.controls.composerSend - 2)  // raw: the Send button's 36 pt
        .contentShape(Circle())
        .background(Circle().fill(Color.primary.opacity(hovering && dictation.phase == .idle ? Wash.hover : 0)))
        .onHover { hovering = $0 }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard pressedAt == nil else { return }
                pressedAt = .now
                if dictation.phase == .idle { dictation.toggle() }
                else if dictation.phase == .recording { pressedAt = .distantPast }  // a tap that stops
            }
            .onEnded { _ in
                defer { pressedAt = nil }
                guard let at = pressedAt else { return }
                // Held (push-to-talk) or a second tap: stop. A quick first tap keeps recording.
                if at == .distantPast || Date.now.timeIntervalSince(at) > 0.5 { dictation.toggle() }
            })
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(dictation.phase == .recording ? "Stop dictation" : "Dictate")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { dictation.toggle() }
    }

    private var help: String {
        switch dictation.phase {
        case .idle: "Dictate: click to start and again to stop, or hold while speaking"
        case .recording: "Listening… click to stop"
        case .transcribing: "Writing it down…"
        case .downloading(let p): "Downloading the speech model: \(Int(p * 100))%"
        }
    }
}
