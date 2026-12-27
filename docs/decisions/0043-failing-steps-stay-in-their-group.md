---
number: 0043
title: Failing steps stay in their step group like the desktop app; a debug setting splits them out
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/product/review-notes.md]
---
**Changed since** (noted 2026-12-28): a collapsed group with a failing step has a red "Failed" badge (ADR 0151).

## Decision

Replaces ADR 0037's one difference from the desktop app, and ADR 0042. A failing step (a tool error, a failed
background task) stays inside its step group, like the desktop app: the group isn't split, isn't marked and
starts collapsed, and its summary has no "✗". Expanded, the failing step still shows its error icon, and its
result starts open.

A debug setting brings the old behaviour back: **Split out failing steps** in the Debug panel
(`debugSplitFailingSteps` in the app's defaults, `TranscriptOutlineBuilder.splitErrors`). With it on, every
failing step, the desktop app's turn tools included, gets its own red, always expanded group with "✗", and the
open transcript is rebuilt at once.

## Why

@Dyqmin chose to match the desktop app, and asked for a way to see failures anyway when a Session looks wrong.

## Replaces / alternatives considered

- **ADR 0037's split** (errors never collapse) and **ADR 0042** (only the desktop turn tools exempt).
- **A subtle failure mark on the collapsed group:** not added; the desktop app shows none.
