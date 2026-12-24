---
number: 0208
title: The Workspace card is one line without a box; the menu compares the Workspaces
status: accepted
date: 2026-12-24
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/workspaces.md]
---
## Decision

Amends ADRs 0090 and 0109.

- **The card is one line:** a 20 pt tile, the name, a chevron right after it, and at the right edge the dot for a Session
  that needs you in another Workspace. No fill until the pointer is over it or its menu is open. The tile's left edge is
  in line with the Section names and Session titles.
- **An Account other than the Default Account** still shows, in tertiary after the name: the login a Session will use stays
  in sight (ADR 0109).
- **"N folders · M Sessions" moves to the Workspace menu**, for every Workspace, with its Account unless it's the default. The
  row's end has a check mark (the current one) or the dot. ⌃1…⌃9 are in the row's tooltip and the Go menu.
- **The menu's actions are New Workspace… and Manage Workspaces…**, a sheet with every Workspace, each opening its editor.
  Add Folder is in the editor; Import Session… is in the File menu (⇧⌘I).

## Why

The card was the heaviest thing in the sidebar and its counts are rarely acted on. In the menu they help compare
Workspaces. The tile keeps its color: the fastest way to see which Workspace this is.
