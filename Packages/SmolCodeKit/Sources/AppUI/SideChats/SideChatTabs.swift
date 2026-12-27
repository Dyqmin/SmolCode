import AppCore

/// A Session's side chats that have a tab in the side pane (ADR 0194), and the one that shows. The others are reached from
/// their markers in the transcript and the pane's + menu. Kept for this run.
struct SideChatTabs: Equatable {
    struct Tab: Identifiable, Equatable {
        var id: SessionID
        /// Its question.
        var title: String
    }

    private(set) var tabs: [Tab] = []
    /// nil: a new side chat, not asked yet.
    private(set) var active: SessionID?
    /// A new side chat was asked for: its tab stays while another one shows.
    private(set) var drafting = false

    /// Whether there's a "New side chat" tab, after the others.
    var showsNew: Bool { active == nil || drafting }

    mutating func open(_ id: SessionID, title: String) {
        if !tabs.contains(where: { $0.id == id }) { tabs.append(Tab(id: id, title: title)) }
        active = id
    }

    mutating func new() {
        drafting = true
        active = nil
    }

    /// The new side chat got its first question: its tab becomes this one's.
    mutating func asked(_ id: SessionID, title: String) {
        drafting = false
        open(id, title: title)
    }

    /// Closes a tab (nil: the new side chat's); the one after it shows, or the one before. False, changing nothing, when
    /// it's the only one.
    mutating func close(_ id: SessionID?) -> Bool {
        let all: [SessionID?] = tabs.map(\.id) + (showsNew ? [nil] : [])
        guard let i = all.firstIndex(of: id) else { return true }
        guard all.count > 1 else { return false }
        let left = all.filter { $0 != id }
        let shown = active == id ? left[min(i, left.count - 1)] : active
        if let id { tabs.removeAll { $0.id == id } } else { drafting = false }
        active = shown
        return true
    }
}

/// What a half-written question is kept under: the Session, and the side chat it's for (nil: a new one).
struct SideChatDraft: Hashable {
    var parent: SessionID
    var chat: SessionID?
}
