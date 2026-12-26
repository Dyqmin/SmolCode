import AppCore
import AppKit
import SwiftUI

/// The logo of the agent that runs a Session (ADR 0213; `Resources/HarnessIcons`).
struct HarnessIcon: View {
    let harness: Harness
    @Environment(\.theme) private var theme

    var body: some View {
        Image(nsImage: Self.image(harness)).resizable().interpolation(.high)
            .frame(width: theme.type.ui, height: theme.type.ui)  // as tall as the text beside it
            .accessibilityLabel(harness.name)
    }

    @MainActor private static var images: [Harness: NSImage] = [:]

    @MainActor private static func image(_ harness: Harness) -> NSImage {
        if let known = images[harness] { return known }
        let url = Bundle.module.url(forResource: harness.rawValue, withExtension: "svg", subdirectory: "HarnessIcons")
        let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
        images[harness] = image
        return image
    }
}

/// Which agent a new Session runs with, changeable until its first prompt, like its folder.
struct HarnessChip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let current: Harness = model.isCodex(id) ? .codex : .claudeCode
        Button { open = true } label: {
            HarnessIcon(harness: current).frame(width: theme.spacing.ml)
            HStack(spacing: theme.spacing.xs) {
                Text(current.name).lineLimit(1)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help("The agent this Session runs with. It can't change after the first message.")
        .accessibilityLabel("Agent: \(current.name)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Harness.allCases) { harness in
                    Button {
                        open = false
                        model.setDraftHarness(harness, for: id)
                    } label: {
                        HarnessIcon(harness: harness)
                        Text(harness.name)
                        Spacer(minLength: theme.spacing.l)
                        if harness == current { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                    }
                    .buttonStyle(CardRowButtonStyle(fill: true))
                }
            }
            .padding(theme.spacing.s)
            .frame(width: 200)
            .environment(model).themedPresentation(theme)
        }
    }
}
