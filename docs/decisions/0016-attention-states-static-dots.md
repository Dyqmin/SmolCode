---
number: 0016
title: Four Attention states as static dots, no pulsing
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/principles.md, docs/product/requirements.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): waiting dots pulse (ADR 0067), and every dot is filled, so states differ by color and motion, not shape (ADR 0078). The four states, the shortcut and the stable positions hold.

## Decision

- Four Attention states: needs you, working, done but not reviewed, idle. Only "needs you" interrupts
  (badge, notification).
- Shown as a dot with distinct color and distinct static shape (filled, ring, half-filled, hollow). No
  pulsing. Same text as hover tooltip, in the Session header and as the accessibility label.
- A shortcut jumps to the next Session needing the user.
- Stable positions: no reordering while the user looks; re-sort only on request or state-group change.

How "needs you" is detected for terminal Sessions is open, see ADR 0025.

## Why

The scarce resource is attention. Color-only and animated signals are inaccessible and distracting.

## Replaces / alternatives considered

- **Pulsing / animated indicators**: rejected, attention-seeking.
- **Live re-sorting by activity**: rejected; rows jump under the cursor.
