---
number: 0090
title: The sidebar holds the traffic lights and a Workspace card; the content sits in a rounded panel with its own header
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md, docs/architecture/workspaces.md, docs/architecture/runners.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): there is a top bar again and no content header (ADR 0103), the panels are flat, not rounded (ADR 0190), Session rows have two lines (ADR 0180), and the Workspace card is one line, its menu with other actions (ADR 0208).

## Decision

Supersedes ADR 0041 (full-width top bar). Part of the redesign after the "Claude Code UI — minimal" design,
taken as direction through native components.

- **No top bar.** The title bar stays hidden. The sidebar's header (`SidebarHeader`) leaves room for the
  traffic lights and has Hide Sidebar and New Session as round ghost buttons; it drags the window.
- **Workspace card** at the top of the sidebar (`WorkspaceCard`): the Workspace's colored tile and initial,
  its name and "N folders · M Sessions", a dot when a Session in another Workspace needs you. It opens the
  **Workspace menu** (a popover, ⇧⌘O): every Workspace with its tile, a dot when a Session there needs you and
  its key (⌃1…⌃9); then Add Folder to <Workspace>…, Edit <Workspace>…, New Workspace…, Import Session… (with
  the Unsorted count). The sidebar's Import footer is gone.
- **Sidebar rows**: the Attention dot (with the Cache ring) and the title. No time on the trailing edge (it's
  in the tooltip). The selected row is filled with the accent, its text in `onAccent`. Section headers are
  quiet captions; their + shows on hover.
- **Content panel**: a new Layout node kind `panel` draws its child on a rounded panel (`radius.panel`,
  `palette.content`). `stack` takes optional `spacing` and `padding` naming `Theme.spacing` tokens. The
  default Layout is `sidebar(sessionList, stack(h, spacing m, padding m: [panel(stack(v: [header,
  overlay(…)])), sideChat]))`; the side chat draws its own panel when open.
- **Header** (component `header`, `HeaderBar`, 72 pt): the Session's title (semibold) with its Attention state
  as a `StatusPill`; under it the **details line** (folder · branch · model · context, monospaced) that opens
  Session details (ADR 0091). Trailing, as round chrome buttons: the changes count `+N −M` (when the Session
  changed files; it opens the changes), MCP servers, the terminal (filled while shown), Session search. With
  the sidebar hidden the header leads with room for the traffic lights, Show Sidebar, New Session and
  "<Workspace> /". It drags the window.
- **Shortcuts**: ⌘B shows or hides the sidebar; ⌘J switches between the native composer and the terminal;
  ⌃1…⌃9 switch to that Workspace; ⇧⌘J goes to the next Session that needs you. The jump bar and its Section
  and Session Pickers (⌃2, ⌃3) are gone; ⌘K finds any Session.
- Components `topBar`, `breadcrumb` and `sessionCards` are removed; a user Layout naming them shows the
  placeholder for an unknown component.

## Why

Dominik chose the design's structure: navigation only in the sidebar, the Session's identity and actions in
one header above its content. The jump bar's Section and Session segments duplicated the sidebar.

## Consequences

- The header's changes count reads the JSONL's edits when a Session opens and after each turn (not while
  streaming), off the main actor.
- Rows lose the visible time since last activity; it's in the row's tooltip.
- The Picker is no longer used for Workspace switching.
