---
number: 0078
title: Every Attention dot is a filled dot; states differ by color and motion
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Amends ADR 0067: only the dot shapes change. Pulses, sounds and the empty idle spot stand as decided there.

| State | Dot | Motion |
|---|---|---|
| Needs you | filled, yellow `#FFD23F` | fast pulse: opacity 30% ↔ 100%, 1 s |
| Working | filled, gray `#8E8E93` | slow pulse: opacity 35% ↔ 100%, 2.2 s |
| Done, not reviewed | filled, green `#4CC38A` | still |
| Idle | none; the space is kept so titles line up | — |

- The Cache ring around the dot uses even sizes (16 pt around an 8 pt dot) and keeps its stroke inside its
  frame, so the dot is centered on 1x displays too.

## Why

@Dyqmin: the half-filled "done" dot read as a glitch or a half-done progress mark next to a filled one; the
dots should be consistent.

## Replaces / alternatives considered

- **A distinct shape per state (ADR 0067):** the ring and the half-filled dot looked inconsistent, and the
  half fill didn't read as "done". Cost of dropping them: the states are told apart by color and motion
  only. With Reduce Motion on, "needs you" (yellow) and "done" (green) differ by color alone, the pair
  red-green color blindness confuses most. The tooltip, the session header text and the accessibility
  label still name the state.
- **A green checkmark for "done":** a shape that means finished, but not a dot; rejected for consistency.
- **A smaller filled dot for "done":** size is a weak signal in a 16 pt spot.
