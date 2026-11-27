---
number: 0044
title: One spring motion token with a slight overshoot, morph-not-pop, Reduce Motion stops all motion
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/product/vision.md, docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

ADR 0018 stays as it was, except for its bounce rule:

- One spring for everything, a theme token in physical terms (mass, stiffness, damping), derived into SwiftUI
  `interpolatingSpring` and `CASpringAnimation`.
- **The default spring overshoots slightly:** mass 1, stiffness 320, damping ratio ζ = 0.8 (damping ≈ 28.6),
  like Droppy (≈ 0.74). It settles in about 0.45 s. No visible bouncing back and forth, no shaking or pulsing.
- Morph, don't pop (unchanged).
- Reduce Motion: the token returns no animation (unchanged).

## Why

@Dyqmin compared our motion with Droppy's and asked for its slight overshoot: the critically damped spring
read as stiff.

## Replaces / alternatives considered

- **ADR 0018's critically damped spring (ζ = 1).**
- **ζ = 0.74 (Droppy):** 0.8 keeps the overshoot just below the point where it reads as a bounce.
