import AppCore
import AppKit
import SwiftUI

/// The logo of the agent that runs a Session (ADR 0213; `Resources/HarnessIcons`).
struct HarnessIcon: View {
    let harness: Harness
    /// Nil: as tall as the text beside it.
    var size: CGFloat?
    @Environment(\.theme) private var theme

    var body: some View {
        Image(nsImage: Self.image(harness)).resizable().interpolation(.high)
            .frame(width: size ?? theme.type.ui, height: size ?? theme.type.ui)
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
