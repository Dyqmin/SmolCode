import Layouts
import SwiftUI

/// How full a usage bar is, as a color (ADR 0065): neutral at first, amber from 60%, red from 85%.
enum UsageLevel: Equatable {
    case neutral, high, critical

    init(_ fraction: Double) {
        self = fraction >= 0.85 ? .critical : fraction >= 0.6 ? .high : .neutral
    }

    /// The bar's fill; the value text uses it too once it isn't neutral.
    @MainActor var fill: Color {
        switch self {
        case .neutral: Color.primary.opacity(0.55)
        case .high: ThemeColor.needsYou.color
        case .critical: ThemeColor.error.color
        }
    }
}
