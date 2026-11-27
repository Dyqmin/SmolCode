---
number: 0018
title: One spring motion token, morph-not-pop, Reduce Motion stops all motion
status: superseded by 0044
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/architecture/layouts.md]
---
## Decision

- One spring for everything, a theme token in physical terms (stiffness, damping), derived into SwiftUI
  `interpolatingSpring(mass:stiffness:damping:)` and `CASpringAnimation`, so AppKit and SwiftUI settle
  identically.
- Morph, don't pop: the Picker grows from the composer; typed `/rev` morphs into the Chip; collapsed steps
  open space first, then content settles; the transcript/terminal toggle is one surface changing content.
- Motion responds, never performs: no bouncing, shaking or pulsing.
- Reduce Motion: when `accessibilityDisplayShouldReduceMotion` is set, the token returns no animation. One
  switch for the whole app, tested as a first-class path.

## Why

A single physical definition keeps mixed AppKit/SwiftUI UI coherent and makes Reduce Motion one switch.

## Replaces / alternatives considered

- **Per-component animation curves**: rejected; inconsistent feel, many Reduce Motion code paths.
