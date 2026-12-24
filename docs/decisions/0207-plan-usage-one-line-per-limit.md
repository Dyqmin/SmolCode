---
number: 0207
title: Plan usage is one line per limit, with the details in a hover card
status: accepted
date: 2026-12-24
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/read-model.md]
---
## Decision

Amends ADRs 0103 and 0108. The Plan usage card at the bottom of the sidebar goes from seven lines to two:

- **One line per limit:** "5h" or "Week", the usage bar with its pace mark, the share used, the time until the reset
  ("4h 23m"). No "Plan usage" title: the labels already say it. A stale share is in tertiary ink.
- **A hover card** beside the sidebar has the rest: the full names, the reset's time, the share of the window that has
  passed (what the pace mark stands for), how old the reading is, and the refresh button while it's stale. The button is
  only there; VoiceOver gets it as an action of the sidebar card.
- **The hover card is the pull requests' one** (ADR 0179), with the same delays (`HoverCardState`). Its bottom edge is
  level with the sidebar card's, so it stays inside the window.

## Why

The card took the height of three Sessions to say two numbers. The rest is looked up now and then.
