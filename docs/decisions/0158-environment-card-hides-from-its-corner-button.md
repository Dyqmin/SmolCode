---
number: 0158
title: The environment card hides from a button in its corner and collapses into it
status: superseded by 0199
date: 2026-12-14
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/layouts.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Amends ADR 0103.

- The top bar's environment card toggle is gone. The card has its own button (`sidebar.right`, a 24 pt ghost
  chrome circle) in its top-trailing corner, `spacing.xs` in; ⌘I still toggles it. The first row (the environment) is the button's height at the same inset, so
  its line sits on the button's center.
- Hidden, the card collapses into that button alone: a small circle of the card's surface in the same corner,
  which shows the card again. The button stays in the same place in both forms: only the surface morphs around it. The change morphs on the one spring (instant under Reduce Motion): the surface
  shrinks or grows toward the corner and changes its corner radius, the rows fade and scale from that corner.
- `aside` (Layouts) still draws a hidden card, and a hidden card still takes no room: the readable column
  re-centers as before. The component reads `ToggleState.asideVisible` and draws its collapsed form. The card's
  room is measured only while it shows. In a window too narrow for the card, neither form shows.

## Why

@Dyqmin wanted the control next to what it controls, rather than in the top bar, and a way back that stays where
the card was.
