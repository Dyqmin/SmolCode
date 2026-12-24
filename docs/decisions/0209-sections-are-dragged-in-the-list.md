---
number: 0209
title: A Section is dragged within the list, not with the system's drag and drop
status: accepted
date: 2026-12-24
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/product/visual-design.md]
---
## Decision

- **Dragging a Section's header lifts it** off the list: solid, with a soft shadow, following the pointer up and down.
  Every Section folds around it while it's up, and the others slide aside to leave a gap where it would land. Letting go
  glides it into the gap; then the Sections open again. Esc puts it back. Near an edge the list scrolls.
- **`SectionReorder` (AppUI) runs it**, with a pan recognizer on the List's table that only takes presses on a header.
  SwiftUI's `DragGesture` never starts in a List row on macOS. The Sections' real order changes once, on the drop.
- **Reopened rows are animated by us** (additive layer springs from the old places): the List animates rows that go, but
  puts new ones in at once.
- **Sessions keep the system's drag and drop.** They go into a Section, not to a place in it.

## Why

With `draggable` the header was a see-through copy over the names it passed, the original stayed in place, macOS showed a
"copy" badge, and nothing moved until the drop.

Not used: SwiftUI's `reorderable` / `reorderContainer` needs macOS 27 (we support 26, ADR 0022) and is documented for items, not
whole Sections. CompatReorderable, its backport, has one flat collection and no edge scrolling on macOS. Reorderable
(visfitness) only works in its own stacks, so the sidebar would no longer be a List.

## Consequences

It relies on the List being an `NSTableView` and on a header being one 36 pt row. `SectionReorderTests` drags a Section in
the real sidebar, so a macOS version that changes that shows up there.
