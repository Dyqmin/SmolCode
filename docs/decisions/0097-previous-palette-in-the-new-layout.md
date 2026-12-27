---
number: 0097
title: The default palette is the previous amber one again, mapped onto the new layout; monochrome becomes a preset
status: accepted
date: 2026-12-01
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): the amber palette is a preset, not the default (ADRs 0098, 0186).

## Decision

Amends ADR 0089 (its palette only; presets, fonts, radii and the layout of ADRs 0090–0096 stay).

- The default palette is ADR 0065's again: amber accent `#E9A23B` (`#B86E00` in light appearance), white on
  it; body `#D8D8DC`, headings `#F4F4F6`; Attention needs you `#FFD23F`, working `#8E8E93`, done `#4CC38A`.
- Its shades map onto the new layout: the window and the sidebar on it `#1A1A1D` (the old sidebar shade), the
  content panel `#141416` (the old main area), tiles `#202024`, raised panels `#2A2A2F`.
- The selected sidebar row has its own tokens, `selection` (amber at 20%, `#E9A23B33`, as in ADR 0065) and
  `onSelection` (heading color), instead of a solid accent fill.
- ADR 0089's monochrome palette is the bundled **Monochrome** preset. **Classic** now only switches to the
  system font and the smaller radii.

## Why

Dominik wanted the previous colors with the new layout.
