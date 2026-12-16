---
number: 0167
title: The sidebar's first snapshot is read at once, so the window's first frame shows the Workspace
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/workspaces.md]
---
## Decision

- **`observeSidebar` starts its GRDB observation with `scheduling: .immediate`:** the first `SidebarSnapshot` is read on
  the main thread when the observation starts (at launch in `AppModel.start()`, and on each Workspace switch), so the
  first layout already has the Workspace, its Sections and rows. Later changes arrive asynchronously, as before.
- **`requestedWorkspaceID` and `activeWorkspaceID` are gone:** they covered the frames between a switch and its
  snapshot. The snapshot is now there when `switchWorkspace` returns, so `currentWorkspaceID` is the Workspace shown
  (and nothing can be left pointing at a deleted Workspace, which `requestedWorkspaceID` could). The offer to stop the
  idle Sessions of the Workspace left is made after the switch, against the Workspace shown.
- **Date formatting warms up off the main thread at launch**, next to the fonts (ADR 0166): each row's tooltip formats
  its last activity, and the first format loads ICU's date patterns (~10 ms).

Release, an index with one Workspace (17 Sessions in 5 Sections), process start to the window on screen, median of 6
alternating launches: 486 ms with the sidebar complete in that first frame, against 404 ms before with the wrong
sidebar, which was complete about 100 ms later. `.immediate` alone was 504 ms; the date warm-up takes 18 ms off it.
Without a Workspace there are no rows and nothing changes.

## Why

A launch trace showed the window's first frame built from the empty default snapshot: a user with Workspaces saw the
no-Workspace hint ("Group your repos into a Workspace…" and its "New Workspace…" button) and no Workspace card, then,
about 100 ms later, the card appeared above the list and the sidebar was built a second time (the `List` is identified
by the Workspace, so it was torn down and remade). Read asynchronously (`.async(onQueue: .main)`), the snapshot reaches
the main queue only after the run-loop pass that builds and commits the window. In the same traces the main thread
finished its launch work at about the same time either way; only the wrong first frame and the jump go.

The read costs ~8 ms ("chosen" membership) to ~15 ms ("folders") on a 1,420-Session index (sqlite3, the same
queries), on the main thread at launch and on a switch.

## Replaces / alternatives considered

- **Keep it asynchronous and hide the hint until the first snapshot:** the window shows ~80 ms sooner, but with an empty
  sidebar that fills in, and the Workspace card pushes the list down when it arrives.
- **Cheaper rows:** removing every modifier of a row (tooltip, context menu, drag and drop, hover, row background,
  accessibility, fading title) together saved ~28 ms of the rows' ~80 ms, none of them alone more than the noise; the
  rest is the `List`'s own per-row hosting.
