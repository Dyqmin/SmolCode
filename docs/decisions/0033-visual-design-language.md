---
number: 0033
title: Visual design language (glass chrome, wash content, floating composer)
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md, docs/product/principles.md]
---
**Changed since** (noted 2026-12-28): the composer is an opaque field in ink (ADR 0100), the spring overshoots slightly (ADR 0044), and the Catch-up card is gone (ADR 0122).

## Decision

The app is drawn with three surfaces: the window, Liquid Glass for floating chrome (toolbar, composer,
Picker, Catch-up card) and flat "wash" fills for things inside content. Continuous corners, a 4 pt grid, a
720 pt readable column, one flat button family. The transcript scrolls under the toolbar and the composer.
The Session header moves into the toolbar (title and subtitle). Details in
[visual-design](../product/visual-design.md).

To float the composer and the Catch-up card, Layout schema v1 gets one more node kind, `overlay`
(`base`, optional `top` and `bottom`), added in a backwards-compatible way: older files still decode.

## Why

- @Dyqmin asked for a design pass in the spirit of Droppy (native, calm, morphing surfaces); M1 used
  default styling.
- Glass only on floating chrome keeps text legible and follows the platform's own rule for Liquid Glass.
- A wash family instead of bordered controls keeps content quiet and leaves color for Attention.

## Replaces / alternatives considered

- **Glass on every card**: blurs text behind text, and makes Attention tints harder to read.
- **Keep the Session header row**: duplicates the window title and costs a row of height.
- **Droppy's slightly bouncy springs**: ruled out by ADR 0018 (no bouncing); kept critically damped.
