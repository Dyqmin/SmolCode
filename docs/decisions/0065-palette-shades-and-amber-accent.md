---
number: 0065
title: Ink is drawn in close dark shades with an amber accent of our own; color carries information
status: superseded by 0089
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/product/visual-design.md, docs/architecture/layouts.md, docs/product/principles.md]
---
## Decision

Supersedes ADR 0035, and changes the Ink colors of ADR 0063. `Theme.surface` stays (`ink` by default,
`system`, chosen in Settings › Appearance). A new token, `Theme.palette` (`Palette`, hex strings, decoded
leniently), holds the app's colors.

- **Shades instead of black (ink):** the window is an opaque `#141416` (no slab fade, no desktop blur), the
  sidebar `#1A1A1D`, Session cards are filled panels `#202024` with no edge (`filledPanel(theme)`), and
  raised panels `#2A2A2F` with a 1 pt edge at white 10% (was white 11.5% and 13%). Depth comes from these
  close shades, not from outlines. The composer keeps its ink glass and edge.
- **One accent of our own:** warm amber `#E9A23B` (`#B86E00` in light appearance), in both surface styles.
  It's set as the window's tint and marks the selected Session, Send and the one primary action, links,
  Picker highlights and focus. It never uses system blue. The sidebar draws its own selection (accent at 20%)
  because the List's highlight always uses the system accent; clicks select, and the arrow keys move.
- **Color carries information:**
  - Attention dots: green `#4CC38A` working, amber `#F2A93B` needs you, violet `#A48BF5` done but not
    reviewed, gray idle. Each still has its own shape.
  - Usage bars: neutral below 60%, amber from 60%, red from 85%. The value turns the same color. The cache
    row isn't a fill level and stays neutral.
  - Inline code: a faint accent tint (13%); file paths are blue-gray `#8FB8E8`, apart from identifiers.
- **Text hierarchy (ink):** body text is `#D8D8DC` (about 85% white), set as the window's foreground style,
  so `.secondary` and `.tertiary` step down from it. Reply headings are `#F4F4F6` and larger (h1 prose + 5,
  h2 + 3, h3+ + 1).

## Why

@Dyqmin: pure black turned out boring. A few close shades give depth that reads richer than borders, a
single accent of our own does most of the work, and color should be used where it carries information.
Body text a step below white cuts glare and gives headings room to stand out.

## Replaces / alternatives considered

- **ADR 0035's slab** (pure black fading to 40% over a desktop blur): replaced by opaque shades.
- **The user's system accent:** replaced by the app's amber, so the app has an identity of its own and
  isn't blue. Principle 5's "the user's accent color" changes accordingly.
- **Amber done-but-unreviewed / green both working and done:** working took green, so done-but-unreviewed
  needs its own hue. Violet keeps it apart from green, amber and gray.
- **Accent via the asset catalog's AccentColor:** macOS uses it only when the user's accent is Multicolor,
  so the tint is set in code from the palette.
- **The List's own selection with `.tint`:** the sidebar highlight ignores it on macOS 26.
