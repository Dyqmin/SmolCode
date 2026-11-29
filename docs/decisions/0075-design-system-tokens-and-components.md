---
number: 0075
title: AppUI uses Theme tokens instead of raw numbers, and shared components instead of copies; a unit test enforces the tokens
status: accepted
date: 2026-11-30
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

**Tokens, not numbers.** Padding, stack spacing, corner radii, font sizes and the sizes of small controls in
AppUI come from `Theme` (module Layouts), never from raw numbers:
- `spacing`: the 4 pt grid plus 2 pt for the tightest gaps: `xxs` 2, `xs` 4, `s` 8, `m` 12, `ml` 16, `l` 20,
  `xl` 24, `xxl` 32 (`xl` was 32 and unused; it is now 24). A tuned value off the scale is written as a sum of
  tokens (a new prompt 28 pt below the turn: `l + s`).
- `radius`: `small` 6, `control` 8 (new: tabs, icon buttons, comment cards), `medium` 10, `bubble` 14,
  `large` 18.
- `type`: the transcript sizes (ADR 0040) plus chrome sizes: `ui` 13, `uiSmall` 12, `uiCaption` 11, `glyph` 9
  (chevrons), `title` 17.
- `controls` (new): `icon` 22 (icon buttons, the dismiss ×), `send` 26 (the round send / stop button).
All decode leniently, like the other tokens.

**Shared components.** A control used in more than one place lives in `Components.swift` (or
`DesignSystem.swift` for surfaces and button styles) and is reused, never rebuilt:
- `MessageField`: a text field with the round send button, for everything you write to Claude outside the
  composer (side chats, diff comments, plan comments, Revise). Return sends, Shift- or Option-Return adds a
  line, Escape cancels, a stop button while busy; one line sits centered beside the button.
  `messageFieldSurface(theme)` is its free-standing wash.
- `IconButton`: a small icon-only button with a hover wash (action bars, panel headers).
- `RemoveButton`: the caption-sized × that removes something from a chip or a comment card.
The composer keeps its own field for now: it carries dictation, the `/` Picker and attachments.

**Enforced.** `DesignTokenTests` (AppUITests) fails on a raw number of 2 or more in `.padding(…)`,
`spacing:`, `radius:` / `cornerRadius:`, `.system(size:)`, and on 22 / 26 in `.frame(width:/height:)`. 0 and 1
are fine. A line that really needs a raw value says why after `// raw:` (optical offsets, a heading's step
above prose, an inset that lines up with a bubble).

## Why

The side chat's field put its cursor low because it was the fourth hand-made copy of "field + send button",
each with its own padding, alignment and key handling. Tokens existed (`Spacing`, `Radius`) but 139 paddings,
24 radii and 27 font sizes in AppUI were raw numbers, many off the documented 4 pt grid. One place per value
and per control keeps every copy alike, and a test keeps it from drifting again.

## Consequences

- Off-grid values were snapped to the nearest step, ties rounding up (6 → 8, 10 → 12, 14 → 16, 5 → 4, 7 → 8,
  12 pt radii → 14, 16 → 14 for the prompt bubble, back to the documented 14). Spacing in compact lists and
  chips grew by up to 2 pt; wash pill buttons are 2 pt shorter (vertical padding 5 → 4).
- New views read `@Environment(\.theme)` for their sizes. A new shared control goes into `Components.swift`
  with a line in visual-design.md, "Shared components".
- Frame sizes of layout (panel and popover widths) are not tokens: they belong to one view each.
