---
number: 0098
title: The default palette is warm stone, from the updated design; amber becomes a preset
status: accepted
date: 2026-12-01
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): this palette is the Stone preset; the default is JetBrains Islands (ADR 0186).

## Decision

Amends ADR 0097 (and ADR 0089's palette). Dominik changed the colors in the "Claude Code UI — minimal" design;
the default palette follows it.

- Ink shades: window and sidebar `#1C1A17`, content panel `#252320`, raised panels `#2B2926`, tiles `#33302C`.
- Text: body `#DCD6CC`, headings `#F8F5EF`.
- Accent: warm near-white `#F3EFE8` with `#1C1A17` on it (near-black `#1C1A17` in light appearance). The
  selected sidebar row is filled with it (`selection` `#F3EFE8`, `onSelection` `#1C1A17`), as in the design.
- Attention: needs you `#FBBF24`, working `#B1AA9F`, done `#4ADE80`. Links in replies stay blue (ADR 0066).
- Ink glass (the composer, the Catch-up card) is tinted with `palette.window` instead of black, so it takes
  each palette's warmth.
- ADR 0097's amber palette is the bundled **Amber** preset; Monochrome and Classic stay.

## Why

Dominik updated the design's colors and asked for them.
