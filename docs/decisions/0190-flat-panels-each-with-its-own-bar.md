---
number: 0190
title: The panels are flat and fill the window, each with a bar of its own, and scroll bars show only while used
status: accepted
date: 2026-12-22
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/files.md, docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/product/requirements.md]
---
**Changed since** (noted 2026-12-28): Files, side chats and Changes are tabs of one side pane with one bar (ADRs 0194, 0196).

## Decision

Supersedes ADR 0137 (8 pt gaps). Amends ADR 0090 (the rounded content panel), ADR 0103 (one full-width top bar),
ADR 0113 (the Files panel's header) and ADR 0180 (the Session row's lines).

- **Flat panels:** the sidebar, the Session, Files and the side chat are square and fill the window. They meet at a
  1 pt hairline, with no gap, corner or shadow; Files and the side chat resize from an 8 pt grab area on it. Small
  things keep their rounding.
- **A bar per panel** (`PanelBar`), all 32 pt with the hairline inside the bottom edge, so together they draw one line:
  - Sidebar (`sidebarBar`): traffic lights, Show Sidebar, New Session, Find Session. Find Session is here because it
    finds Sessions; it doesn't search the open one.
  - Session (`topBar`): folder / title, cache timer, Terminal, Files. With the sidebar hidden it also takes the sidebar
    bar's controls, so the title stays clear of the traffic lights.
  - Files: tabs, Find in Files, the tree's toggle, close. Files · Session · Git moves from over the tree to right under
    the bar, across the panel; the path sits over the code.
  - Side chat: title, new, close.
- **The Session's bar reads its panel's position**, not the sidebar's toggle, to know whether it holds those controls.
  The split view moves its columns about 3 frames after the toggle; following the toggle, the bar drew the controls
  twice or the title under the traffic lights meanwhile (on 41 of 41 toggles; none after).
- **Scroll bars:** the thin system ones, shown while scrolling and for a moment when the pointer enters a panel. The app
  registers `AppleShowScrollBars = WhenScrolling` as a default, so "Always" in System Settings still wins. The
  environment card no longer keeps room for a wide scroll bar.
- **Session row:** the Attention dot moves to the second line, after the pull requests, and the forks chevron to the end
  of the first, centered over it.

## Why

Dominik wanted the Session's panel without rounded corners and the padding around it, tried it on a branch and kept
it. One bar across three panels put the Files panel's controls in a second row and its list switch out of sight. With
a mouse connected, macOS showed up to four wide scroll bars at once. The dot on the first line kept the chevron away
from the edge.

## Alternatives considered

- **Scroll bars that stay while the pointer is in a panel:** needs a scroller of our own; the system's was enough.
- **The environment card's branch and changes in the Session's bar**, the rest in a popover: Dominik turned it down, it
  would bloat the bar. The card stays.

Open, for later: narrow windows, where Files still only shrinks (it could cover the Session or drop its tree).
