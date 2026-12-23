---
number: 0198
title: The app icon is a small mouse steering a terracotta head by two cables
status: accepted
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Supersedes ADR 0079 (stacked Session cards). The packaging stays: an Icon Composer package,
`SmolCode/AppIcon.icon`, macOS only, from which Xcode builds the glass icon and the `.icns`.

- Motif: a white mouse behind a boxy terracotta head with two dark eyes, holding a cable in each paw.
- Three glass groups, front to back: mouse, cables, head. Each has its own neutral shadow, so the paws and cables
  sit above the head. Translucency is off, so the colors stay those of the flat art.
- Background: a solid `#1E1F22`, set as the package's fill and not as a layer, so macOS applies its own shape and
  appearances.
- The art is flat SVG on the 1024 pt canvas (`Assets/`). After an edit, check that it renders with `ictool` (inside
  Icon Composer.app). Leave out `color-space-for-untagged-svg-colors: "srgb"`: `ictool` 27.1 refuses the package with it.

## Why

@Dyqmin drew a new icon for the app: something small at the controls of something bigger.

## Replaces / alternatives considered

- **The stacked cards with an amber dot (ADR 0079):** replaced. The icon no longer echoes the Attention dot.
- Cost: at 32 px the whiskers and cables mostly disappear, and the dark tinted appearance has low contrast.
