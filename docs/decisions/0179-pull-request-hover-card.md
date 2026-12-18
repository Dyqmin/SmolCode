---
number: 0179
title: The sidebar's PR list is a hover card beside the sidebar, without a popover's arrow
status: accepted
date: 2026-12-18
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/workspaces.md]
---
## Decision

Amends ADR 0177: hovering a Session's PR glyph opens a **hover card**, not a popover.

- **No arrow:** the card is a borderless child panel of the window (`hoverCard(isPresented:rows:card:)`,
  `HoverCardAnchorView`). It starts just right of the sidebar, and its first row is level with the hovered row,
  like the desktop app's. It stays on screen, moves with the window and hides when the app is inactive.
- **Look:** the raised panel (`raisedPanel`, radius 22, the ink raised shade and edge, glass on the system surface).
  The window draws the shadow, since a SwiftUI shadow would cover the badge and take its hover. The card is 352 pt
  wide, with 8 pt padding. Rows have radius 14 and a wash on hover. Each row shows the title (13 pt, regular), then
  the state's glyph and name · `repo #N` · `+N −M` (12 pt).
- **Numbers verbatim:** PR numbers and line counts are written as they are ("#26428"); SwiftUI's localized
  `Text` had shown "#26,428".
- The card takes the first click (a row opens in the browser), then closes so it doesn't come back with the app.

## Why

Dominik compared ours with the desktop app's: the popover's arrow pointing at the Session and the bold, cramped
rows read worse than the desktop app's plain card.

## Alternatives considered

- **Hide the popover's arrow:** `NSPopover` only offers that through private API.
- **An overlay inside the window:** the sidebar's List clips it, so it can't reach past the sidebar.
