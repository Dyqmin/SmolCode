---
number: 0188
title: One rule each for hover washes, the current choice and button order
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/product/principles.md, docs/architecture/runners.md]
---
## Decision

- **Washes:** what has no fill of its own gets `Wash.hover` (7%), `Wash.on` (10%) or `Wash.pressed` (14%). What has a
  resting fill deepens its own, as before.
- **The current choice** in a menu or Picker has a checkmark at the row's end; the row keeps its icon.
- **Button order:** refusing or going back leads, the primary button ends the row. Approval cards become Deny, then Always
  Allow, Allow for This Session, Allow Once.

## Why

The design audit of 2026-12-22 found hover washes from 4% to 12%, a checkmark that sometimes replaced the row's icon, and
approval cards with the primary button on the left while plans, questions and sheets have it on the right.

## Alternatives considered

- **The primary button on the left everywhere:** macOS sheets and alerts end with it, and those can't change.
