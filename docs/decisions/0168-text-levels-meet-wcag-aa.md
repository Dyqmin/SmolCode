---
number: 0168
title: Every bundled palette's text levels meet WCAG AA on every surface
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md]
---
## Decision

- **Text levels in every bundled ink palette (dark and light) meet WCAG 2.1 AA** against every surface text sits on
  (`window`, `sidebar`, `content`, `panel`, `raised`, `field`): `body`, `heading`, `text`, `textSecondary` and
  `textTertiary` at least 4.5:1, `textQuaternary` (separators, disabled) at least 3:1.
  `PaletteContrastTests` checks it for every bundled preset, so a new or edited preset can't fall below it.
- **Only `textTertiary` and `textQuaternary` changed**, each moved toward white (dark) or black (light) in its own
  hue until it passed on its worst surface, no further. The secondary levels already passed. New values
  (tertiary / quaternary):
  - Stone (default): dark `#9D978D` / `#7D7973`, light `#6C655D` / `#878179` (ADR 0099 had `#968F85` / `#5C5750`).
  - JetBrains Islands: dark `#979BA1` / `#797C83`, light `#666975` / `#828692`.
  - Amber: dark `#919196` / `#737376`, light `#68686E` / `#85858A`.
  - Monochrome: dark `#86868D` / `#6A6A6F`, light `#6A6A73` / `#87878D`.
- **Sidebar Section headers move up a level:** `textSecondary` in medium weight (was `textTertiary`, regular), still
  `uiSmall` (12 pt) under the 13 pt rows. Passing AA wasn't enough: a 12 pt regular header at 4.5:1 next to rows at
  12.9:1 still read as hard to see.
- **Labels in replies** (a code block's language) use the palette's `textTertiary` instead of the body color at
  38% (2.8:1). The horizontal rule, a line rather than text, keeps the 38% body color.
- **The macOS preset is unchanged:** it draws the system's label colors (ADR 0124), and `tertiaryLabelColor`
  in dark mode is about 2.3:1. That is Apple's choice; it isn't ours to retune.

## Why

Dominik found the dark UI hard to read: secondary text (Section headers, tool rows, the breadcrumb, reset times)
looked dark gray on dark gray. Measured, the secondary level passed everywhere, but `textTertiary` fell below AA
in every bundled palette: JetBrains Islands dark 4.26 on the sidebar and popovers and 3.65 on panel tiles,
Monochrome dark down to 3.4, and the light palettes down to 3.1. `textQuaternary`, the breadcrumb's `/`, was
1.6–2.4. On the lifted colors, the Section headers were still hard to find among the rows, so they moved to the
secondary level.

## Consequences

- Tertiary text is a little brighter (dark) or darker (light). In Stone dark it now sits close to secondary
  (4.53 vs 4.83 on `panel`); the hierarchy there leans more on size and weight.
- Separators and disabled text are visibly brighter.
- User presets are not checked; they keep whatever colors they set.
