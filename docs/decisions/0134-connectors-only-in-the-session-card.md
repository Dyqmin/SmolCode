---
number: 0134
title: Connectors are switched only from the Session card's Connectors row; no composer button
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/product/review-notes.md]
---
## Decision

ADR 0133 stays as it was, except the composer button. Dominik: a button beside the composer's + and a row in the
Session card are two instances of the same thing in one view, which confuses. He chose the card row only (over
"one at a time" and "composer button only").

- **No Connectors button** beside the composer's +, and none in the top bar (removed by ADR 0133). The composer is
  as it was before ADR 0133.
- **The Session card's Connectors row** ("5 on", "4 of 6 on") is the one place to switch them. Opened, it holds
  everything the popover had: the switches, Refresh, Manage… (the Connectors sheet), "Use for new Sessions in
  `<folder>`" when the switches differ from the folder's default, and a footnote with the status's age, where
  switches apply, and how many more are off because they need a sign-in or failed.
- With the card hidden (⌘I, or a window too narrow for it), Connectors are reached with ⌘I or `/mcp`.

## Why

One place per control. The card already says where and with what a Session runs; its row shows the count without
opening anything.

## Consequences

- No popover for Connectors any more; the row's open state is remembered across launches.
- In a narrow window the switches are one ⌘I away (the card may then overlap less room for the transcript).
