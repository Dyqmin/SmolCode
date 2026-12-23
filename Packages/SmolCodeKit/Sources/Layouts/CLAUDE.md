# Layouts

Component registry, Layout files, theme tokens, the spring. Read [layouts](../../../../docs/architecture/layouts.md) first.
A panel beside the Session is a `SidePanel` (AppUI, ADR 0193), registered with a `SidePanelSpec`. `PanelShell` (AppKit, ADR 0202)
places and slides the panes; SwiftUI stays inside them. What doesn't move with its pane goes in a `SlideAnchor`.
There is one spring token; it returns no animation under Reduce Motion. A bad Layout renders a placeholder, never crashes.
