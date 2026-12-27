---
number: 0096
title: The selected Session shows a Side chat row in the sidebar; the side chat panel and the terminal take the design's look
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/read-model.md]
---
**Changed since** (noted 2026-12-28): the sidebar row is gone (ADR 0100), and side chats are tabs of the side pane (ADR 0194).

## Decision

Amends ADR 0074 (side chats stay forks, opened in a panel beside the Session, marked where they branched).
Part of the redesign after the "Claude Code UI — minimal" design.

- **Sidebar:** under the selected Session, when it has side chats, one quiet indented row, "Side chat" (or
  "Side chats · N"), shows or hides the panel; it's washed while the panel is open. Side chats themselves are
  still not Session rows, and stay out of Unsorted and Session search.
- **Panel:** its own content panel beside the Session's (ADR 0090). The header is a title, "Side chat", with a
  `/btw` pill, and "Asks about “<Session>” · the Session keeps going" under it; + and × as ghost chrome
  buttons. Tabs show only when there's more than one side chat or a new one beside existing ones.
- **Marker:** the caption where a side chat branched is a small pill between the hairlines.
- **Terminal:** the terminal surface sits inset in the content panel, on the window's shade with a hairline
  edge and `radius.large − xxs` corners.
- The design's "won't touch files" isn't shown: side chats are full Sessions that can use tools (ADR 0074).

## Why

Dominik chose the design, which makes a running side chat findable from the sidebar.
