---
number: 0102
title: Ink has a light tone, with a light palette per preset
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): Appearance is Dark, Light or Match system for every theme (ADR 0124).

## Decision

Amends ADR 0065 ("ink is always dark"). Ink keeps its look (opaque close shades, filled panels, ink glass with an
edge) and gains a light tone.

- Settings › Appearance has three choices: **Ink dark** (default), **Ink light**, **System**. Stored as the
  existing `surfaceStyle` plus a new `inkTone` (`dark` | `light`) in the app's UserDefaults.
- `Theme` gets `lightPalette` and `inkTone`. `Theme.resolved(surface:tone:)` copies `lightPalette` into
  `palette` for light ink, so every view that reads the palette works unchanged.
- A preset's `lightPalette` is decoded leniently onto `Palette.light` (not the dark defaults), so a user preset
  that only changes its dark colors still gets a sensible light tone.
- `Palette.light` is the warm stone turned over: window and sidebar `#EFEBE4`, content panel `#FAF8F4`, tiles
  `#E9E4DC`, raised panels and fields white with a `#DDD7CD` edge; text `#24211D` / `#645D54` / `#7D766C` /
  `#B5AEA3`, body `#3A3530`, headings `#1C1A17`; accent and selection warm near-black `#1C1A17`; link
  `#2F6BD8`; needs you `#D97706`, done `#16A34A`. Amber and Monochrome have light palettes of their own.
- What assumed dark now follows the tone (`Theme.isDarkInk`): the window's color scheme, the raised panel's
  edge (black 8%) and shadow (14%), the ink glass edge (black 6% → 12%), reply washes (black), the approval
  card's shadow, and visuals' web views (light appearance).
- Fixed on the way: the transcript was handed `Theme.default` instead of the environment's theme, so replies
  always used the default palette (invisible in dark ink with the default preset, wrong with Amber or
  Monochrome, unreadable in light ink). It now takes the environment's theme and rebuilds its rows when it changes.

Not done: following the system's light/dark automatically while in ink. The root sets the color scheme itself,
so it would need the system appearance observed separately; a later ADR if wanted.

## Why

Dominik asked for a light mode of the ink theme. A tone on the existing surface (rather than a new surface
style) keeps the `surface == .ink` branches as they are and makes the light colors data, like the dark ones.
