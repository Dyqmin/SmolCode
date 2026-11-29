---
number: 0069
title: Attention sounds are off until chosen, and play only for Sessions the app runs
status: proposed
date: 2026-11-29
decided-by: Claude (reported by @Dyqmin)
affects: [docs/product/requirements.md]
---
## Decision

Amends ADR 0067's sounds:

- No default sound: both events are **None** until the user picks one in Settings › Sounds (was Glass for
  "needs you" and Tink for "finished").
- Sounds play only for Sessions this app runs (a headless runtime or its embedded terminal), not for
  Sessions it only watches through their JSONL (for example a `claude` in another terminal).

## Why

@Dyqmin heard the macOS "not allowed" sound now and then while the app was in the background, and never
after closing it. The likely cause: Tink played whenever any watched Session finished a turn, including one
running in his own terminal, and a short system tick from a background app reads as an error alert.

## Replaces / alternatives considered

- **Keep defaults, pick a more distinct system sound:** still a sound nobody chose, from an app in the
  background.
- **Sounds for every watched Session:** the user is already watching a Session that runs in their terminal;
  a second signal from another app is noise.
