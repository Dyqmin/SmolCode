---
number: 0124
title: Appearance is Dark, Light or Match system for every theme; the System look is the macOS theme
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Amends ADR 0035, 0065 and 0102 (Settings › Appearance as Ink dark / Ink light / System). The two Settings now each
pick one thing:

- **Theme** picks the colors, fonts and sizes, and the surface: every preset draws `ink` (its own colors) except a
  new bundled **macOS** preset (`theme-macos.json`, `{"surface": "system"}`), which is the old System look: system
  window backgrounds and clear Liquid Glass. A user preset can pick either with `"surface"`.
- **Appearance** picks the tone for every theme: **Dark** (default), **Light** or **Match system**, stored as
  `appearance` (`dark` | `light` | `system`) in the app's UserDefaults. It sets `NSApp.appearance` (nil for Match
  system, so Settings and sheets follow too), and `SystemAppearance` observes `NSApp.effectiveAppearance` for the
  system's tone. `Theme.resolved(tone:)` takes the tone only; the surface stays the preset's.
- Ink can now follow the system (the step ADR 0102 left for later), and the macOS look can be forced dark or light.
- `AppearanceMode.migrate` moves the old settings once: `surfaceStyle = system` becomes the macOS preset with Match
  system (the same look as before); ink keeps its preset, and its `inkTone` becomes Dark or Light. The old keys are
  removed.

## Why

Dominik found theme settings confusing: with Appearance on System, choosing JetBrains Islands seemed to do nothing,
because the System surface ignores a theme's colors by design. The System appearance was in effect a theme of its
own; as one, every combination of the two pickers does something visible.

## Replaces / alternatives considered

- **An extra "Ink (match system)" appearance:** fixes the missing case but keeps two pickers that overlap.
- **System surface using the theme's colors:** would remove the macOS/glass look.
