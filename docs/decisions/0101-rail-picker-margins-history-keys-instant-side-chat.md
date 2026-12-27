---
number: 0101
title: A rail holds the traffic lights while the sidebar is hidden; the side chat panel opens without animating; history keys are Return and ⇥
status: accepted
date: 2026-12-01
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/commands.md, docs/product/visual-design.md, docs/product/requirements.md]
---
**Changed since** (noted 2026-12-28): the rail is gone (ADR 0103), and the panels beside the Session slide (ADR 0202). The history keys hold.

## Decision

Amends ADRs 0090, 0093 and 0096.

- **Rail.** The `sidebar` Layout node takes an optional `rail`, shown at the leading edge while the sidebar is
  hidden. The default Layout's rail is component `sidebarRail` (`SidebarRail`): a strip on the window's shade,
  as wide as the traffic lights' room minus `spacing.m`, with Show Sidebar and New Session stacked under the
  lights. The content panel starts right of it, so the lights never sit on its edge. The header then only leads
  with "<Workspace> /".
- **Side chat panel** opens and closes without animation: a springing width re-laid out every row of the main
  transcript on every frame, which made opening laggy.
- **Picker lists** keep their vertical inset as scroll content margins, so scrolling to the highlighted row no
  longer drops the top padding.
- **Prompt history:** Return puts the prompt in the composer, ⇥ switches scope (caught with a key monitor,
  `TabKeyMonitor`, since the search field took Tab for focus); ⌘Return no longer opens the Session. Session
  search's ⇥ uses the same monitor.

## Why

Dominik reported a laggy side chat, the traffic lights over the panel with the sidebar hidden, a missing top
padding in the commands list, and a broken Tab in recent prompts, and asked for Return to insert and Tab to
switch groups only.
