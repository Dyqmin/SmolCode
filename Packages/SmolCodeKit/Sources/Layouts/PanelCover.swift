import SwiftUI

/// A side panel maximized over the Session (ADRs 0195, 0202). `PanelShell` runs it.
@MainActor @Observable
public final class PanelCover {
    /// What was asked for.
    public private(set) var wanted = false
    /// It's in place, and the Session is hidden under it.
    public internal(set) var settled = false

    init() {}

    public func toggle() { wanted.toggle() }
    public func end() { if wanted { wanted = false } }
}
