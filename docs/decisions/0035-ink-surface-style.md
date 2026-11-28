---
number: 0035
title: Ink surface style (dark slab window, ink glass), selectable
status: superseded by 0065
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

`Theme` gets a `surface` token: `ink` (the default) or `system`. It's chosen in Settings (Appearance) and
stored in the app's UserDefaults (`surfaceStyle`).

- **ink**: the app is always dark. The window is a slab that is pure black through the top third, then fades to 40% black at the bottom, over a thin blur of the desktop (as Droppy does). Floating chrome is Liquid Glass tinted black at 75% with a 0.5 pt hairline edge, brighter at the top (16% → 4% white). Wash surfaces inside content are
  unchanged.
- **system**: what ADR 0033 describes: system window backgrounds, clear glass, no stroke, light and dark
  from the system.

This amends ADR 0033: its "system window backgrounds", "glass never gets a stroke" and "light and dark
come from the system" now hold for `system` only.

## Why

- @Dyqmin asked for a background like Droppy's: a dark, mostly opaque panel over a hint of the desktop,
  with a lit edge. That look needs a dark slab and a stroke, which ADR 0033 ruled out.
- As a token, it stays data (principle 6): Layouts and mods read `theme.surface`, and people who want light
  mode keep it.

## Replaces / alternatives considered

- **Ink only, no setting**: drops light mode for everyone.
- **A translucent slab (72%, then 90% black over a desktop blur)**: tried first, then opaque black; @Dyqmin chose a top-to-bottom fade; a fade to 70% let too little through (the material adds its own tint), so it ends at 40%.
- **Ink glass on floating chrome only**: inside a window glass blurs the transcript, not the desktop, so it
  doesn't give the slab look on its own.
- **Replacing the sidebar's material**: SwiftUI on macOS has no supported way (`containerBackground(for:
  .navigation)` is unavailable); the sidebar keeps the system material, which reads as a lighter panel
  beside the slab.
