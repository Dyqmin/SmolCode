---
number: 0079
title: The app icon is a stack of Session cards with one amber "needs you" badge, authored in Icon Composer
status: superseded by 0198
date: 2026-11-30
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md]
---
## Decision

- The app icon is `SmolCode/AppIcon.icon`, an Icon Composer package (Liquid Glass, macOS only), set as the
  target's `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`. Xcode builds both the glass icon (`Assets.car`)
  and the `AppIcon.icns` fallback from it.
- Motif: three rounded cards stacked upward (Sessions), lighter toward the front, and one filled amber dot
  (`#E9A23B`, the accent) as a badge on the front card's top-right corner: one Session needs you.
- Background: an ink gradient, `#2A2A2F` at the top to `#141416` at the bottom. Cards `#3C3C44`, `#5A5A64`,
  `#8E8E98`, each its own glass group; the front card is opaque so the cards behind don't show through.
- The art is flat SVG on the 1024 pt canvas (`Assets/`); edit the `.icon` in Icon Composer or by hand and
  check it renders with `ictool` (inside Icon Composer.app).

## Why

The Attention dot is the one idea only this app has and it appears all over the UI, so the icon echoes it.
"Many Sessions, one needs you" is exactly the audience (vision.md). The palette is the app's own: ink and
the single amber accent, nothing borrowed from Anthropic's marks.

## Replaces / alternatives considered

- **Prompt chevron `›` and the amber dot:** clearly a developer tool, but chevrons are common among terminal
  apps.
- **A lone amber dot, a sleeping cursor, a feather, a pebble:** too abstract, or not about attention.
- **A white front card with the dot and a title line:** read as a credit card.
- Cost: in the tinted appearance every layer takes the same tint, so the badge stands out by shape and
  shadow only. The plain cards could also suggest files or windows.
