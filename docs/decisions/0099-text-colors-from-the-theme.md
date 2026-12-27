---
number: 0099
title: Text colors come from the theme's text levels, also in the sidebar, popovers, sheets and AppKit text
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): the tertiary and quaternary colors were raised to meet WCAG AA (ADR 0168).

## Decision

- `Palette` has four text levels: `text` (primary chrome text), `textSecondary`, `textTertiary`,
  `textQuaternary`. Warm stone: `#F3EFE8`, `#A39C92`, `#968F85`, `#5C5750` (from the design); the Amber and
  Monochrome presets have their own. `body` and `heading` stay the reply text colors.
- In ink, `.themedText(theme)` maps SwiftUI's `.primary`, `.secondary` and `.tertiary` to them, at the window's
  root and on the sidebar's List.
- Where the system restyles relative levels (the sidebar List's section headers and rows), views use fixed
  colors from `theme.textColor(_:)`. The Cache ring's track and arc use the secondary level.
- Popovers and sheets use `.themedPresentation(theme)`: the text levels on an opaque `palette.raised`
  background instead of the system glass.
- AppKit text (the composer's text view and placeholder, the diff table's numbers and lines, the Plan view)
  reads `ThemeText.color(_:)`. The system surface style keeps the system's label colors everywhere.

## Why

Dominik saw cool system grays in the sidebar (Section headers, Session names) under the warm palette: SwiftUI's
hierarchical colors and AppKit's label colors ignored the palette, and the sidebar List dimmed its headers
further.
