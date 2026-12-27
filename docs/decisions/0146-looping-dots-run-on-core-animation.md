---
number: 0146
title: The Attention dot's pulse and the working dots run on Core Animation, not a SwiftUI timeline
status: accepted
date: 2026-12-10
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/principles.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): the working dots are gone (ADR 0155). The pulse holds.

## Decision

Amends how ADR 0067's pulse and ADR 0105's working dots are drawn; what they look like doesn't change. Both are
`LayerDots`: an `NSView` whose dots are `CALayer`s, each with a looping opacity animation the render server runs
(the pulse: down to its minimum and back, eased like the cosine it was, once per period; the working dots: lit at
once, fading to 0.3 over the second, a quarter second apart, now smooth instead of stepped at 10 Hz). Each cycle
starts at a whole period of `CACurrentMediaTime`, so dots in the same state still pulse together. Reduce Motion
keeps them still.

## Why

A `TimelineView` at 30 fps (10 fps for the working dots) made SwiftUI update and AppKit lay out the window on every
frame. With one Session needing you, the debug app sat at 11–20% CPU while idle (sampled: most of it the window's
layout pass), and the layout churn kept freed memory around. Measured in a test window over a 300-row list (Debug):
115% CPU with the timeline, 0.1% with Core Animation, the same as a still dot.

## Consequences

- No app code runs while the dots animate; a dot whose view leaves the window gets its animation again when it's
  back.
- The animation curve lives in `LayerDots`; `AttentionPulse.opacity(at:)` stays as the curve it follows.
