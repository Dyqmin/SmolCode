import AppCore
import Foundation

/// The side pane's tabs (ADR 0194): which are in its bar, which one shows, and whether the pane is open. A tab is
/// named by a `ComponentID`. The pane itself is the side panel `sidePane`; open and close it here, not through its
/// `PanelState`, so that `isShown` follows.
@MainActor @Observable
public final class SidePaneState {
    /// In the bar, in the order they were opened.
    public private(set) var tabs: [ComponentID]
    public private(set) var selected: ComponentID?
    /// Tabs whose views exist: each from when it's first shown until it or the pane closes.
    public private(set) var built: Set<ComponentID> = []
    /// Still as the last launch left it: nobody asked for the pane yet, so it doesn't take the keyboard.
    @ObservationIgnored public private(set) var restored = true

    @ObservationIgnored private let pane: PanelState
    @ObservationIgnored private let defaults: UserDefaults?
    /// Whether each tab is showing, an object per tab: showing one redraws only what reads that one.
    @ObservationIgnored private var shown: [ComponentID: PanelState] = [:]
    /// The tab that's showing, not observed: read when a tab's object is made, which mustn't follow the selection.
    @ObservationIgnored private var showing: ComponentID?
    /// The last tab was closed: it stays in the bar while the pane slides out, and goes when the pane opens again.
    @ObservationIgnored private var emptied = false

    /// Kept in `defaults` as "sidePaneTabs" and "sidePaneTab"; `pane` remembers whether it's open. `first`: the tab of a
    /// pane that has none remembered.
    init(pane: PanelState, defaults: UserDefaults? = nil, first: ComponentID = .filesPanel) {
        self.pane = pane
        self.defaults = defaults
        let saved = (defaults?.stringArray(forKey: "sidePaneTabs") ?? []).map { ComponentID(rawValue: $0) }
        var tabs: [ComponentID] = []
        for id in saved where !tabs.contains(id) { tabs.append(id) }
        if tabs.isEmpty, pane.open { tabs = [first] }
        self.tabs = tabs
        let last = defaults?.string(forKey: "sidePaneTab").map { ComponentID(rawValue: $0) }
        selected = last.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.first
        if pane.open, let selected {
            built = [selected]
            showing = selected
        }
    }

    public var isOpen: Bool { pane.open }
    /// The pane maximized over the Session. Not remembered.
    public let cover = PanelCover()

    /// Whether the pane is open on this tab.
    public func isShown(_ id: ComponentID) -> Bool { state(of: id).open }

    /// Opens the pane on this tab, adding it to the bar if it isn't there.
    public func show(_ id: ComponentID) {
        restored = false
        if !pane.open {
            if emptied { tabs = [] }
            built = []
        }
        emptied = false
        if !tabs.contains(id) { tabs.append(id) }
        if selected != id { selected = id }
        if !built.contains(id) { built.insert(id) }
        pane.open = true
        changed()
    }

    /// Puts a tab in the bar without showing it: something that goes on running needs its tab (a Session's terminals).
    public func keep(_ id: ComponentID) {
        guard emptied || !tabs.contains(id) else { return }
        emptied = false
        if !tabs.contains(id) { tabs.append(id) }
        if selected == nil { selected = id }
        changed()
    }

    /// Shows this tab, or closes the pane when it's showing already (its shortcut).
    public func toggle(_ id: ComponentID) {
        if isShown(id) { closePane() } else { show(id) }
    }

    /// The window's toggle: closes the pane, or opens it as it was; on `first` when it has no tabs.
    public func togglePane(first: ComponentID = .filesPanel) {
        if pane.open { closePane() } else { show(emptied ? first : selected ?? first) }
    }

    /// Takes a tab out of the bar; the one after it shows (or the one before). Without tabs the pane closes.
    public func close(_ id: ComponentID) {
        guard let i = tabs.firstIndex(of: id) else { return }
        restored = false
        guard tabs.count > 1 else {
            emptied = true
            closePane()
            return
        }
        tabs.remove(at: i)
        built.remove(id)
        if selected == id {
            let next = tabs[min(i, tabs.count - 1)]
            selected = next
            built.insert(next)
        }
        changed()
    }

    /// Closes the pane; its tabs are there when it opens again.
    public func closePane() {
        pane.open = false
        changed()
    }

    private func state(of id: ComponentID) -> PanelState {
        if let state = shown[id] { return state }
        let state = PanelState(open: showing == id)
        shown[id] = state
        return state
    }

    private func changed() {
        showing = pane.open ? selected : nil
        for (id, state) in shown where state.open != (id == showing) { state.open = id == showing }
        defaults?.set(emptied ? [] : tabs.map(\.rawValue), forKey: "sidePaneTabs")
        defaults?.set(selected?.rawValue, forKey: "sidePaneTab")
    }
}
