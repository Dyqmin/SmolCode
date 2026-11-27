---
number: 0009
title: No hidden-PTY Strategy
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md]
---
## Decision

There is no Strategy that drives the interactive TUI with synthetic keystrokes behind a native UI.

## Why

- The TUI layout, prompts and key handling change between CLI versions; scraping and replaying them is
  fragile and fails silently.
- Native UI needs come from the headless Strategy (ADR 0008); full CLI fidelity comes from the visible
  embedded terminal (ADR 0007). A hidden PTY gets the weaknesses of both.

## Replaces / alternatives considered

- **Hidden PTY with screen scraping**: considered as a way to get native UI on subscription billing;
  rejected for fragility.
