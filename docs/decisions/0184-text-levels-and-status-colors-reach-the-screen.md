---
number: 0184
title: Text levels are the theme's own style, and status colors are fitted to what they sit on
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md]
---
## Decision

Extends ADR 0168, which set the palettes' contrast but not what was drawn.

- **`.textSecondary`, `.textTertiary`, `.textQuaternary`** (`TextLevelStyle`) replace SwiftUI's `.secondary` and so on in
  AppUI. `DesignTokenTests` refuses the old ones.
- **On the selected row** the Attention dot, the cache ring and the PR mark are fitted to its fill: the palette's color,
  moved toward the row's text color only as far as 3:1 needs (`Contrast.fitted`). Quiet text there is 70% (was 60%).
- **Mode and status pills:** text in a status color on a wash of that color is fitted to 4.5:1 the same way.
- **Light palettes:** `needsYou`, `done` and `working` are at least 3:1 on the sidebar, content and raised panels; `added`,
  `removed` and `link` at least 4.5:1 on content and raised panels. Each moved only as far as it had to. Dark palettes
  passed already, except JetBrains Islands' `link`, by a hair.
- **`Hairline` replaces `Divider`** everywhere but in menus and system Pickers.

`PaletteContrastTests` checks all of it for every bundled preset, dark and light.

## Why

The palettes passed AA but the screen didn't: captions measured 1.7 to 3.2:1. Applied straight to a `Text`,
`.foregroundStyle(.secondary)` ignores the levels `themedText` sets and draws the first level at 50%, `.tertiary` at 25%;
on any other view the levels work, so it went unnoticed. The selected row is the opposite tone of the sidebar in the
Stone and Monochrome themes, so in dark its amber and green dots were 1.5:1. Found in the design audit of 2026-12-22.

## Alternatives considered

- **Brighter palette values:** they'd still be faded, and the places that worked would get too bright.
- **A quieter selection fill:** changes the look of ADR 0097 to fix the marks on it.

## Limits

- Merged PRs keep the system purple (about 3.1:1 on Stone's selected row).
- The macOS preset draws the system's label colors, as in ADR 0168.
