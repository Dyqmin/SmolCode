# Layouts

Component registry, Layout files, theme tokens, the spring. Read [layouts](../../../../docs/architecture/layouts.md) first.
A panel beside the Session is a `SidePanel` (AppUI, ADR 0193), never its own `SlidingPanel`.
There is one spring token; it returns no animation under Reduce Motion. A bad Layout renders a placeholder, never crashes.
