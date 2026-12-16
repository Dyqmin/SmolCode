---
number: 0172
title: A sent prompt shows the Session as starting until the process takes it
status: accepted
date: 2026-12-17
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md]
---
## Decision

From Return until the headless process takes the prompt (the shell's `PATH` read of ADR 0171, a draft's checkout,
the spawn), the Session doesn't look idle:

- the composer's placeholder says **"Starting Claude…"** (then "Claude is working… Esc stops" as before);
- its Attention state is **working**, so the sidebar dot shows it.

Both read `AppModel.startingPrompts`, which already holds the prompt for that window (ADR 0171). There's no Stop
button yet: there's no process to interrupt.

## Why

The prompt showed at once, but the composer kept its idle placeholder until the process was running, so a send
looked ignored. Opened from the Dock, the first send of a launch waits about 1 s for the shell's `PATH`.

Run from Xcode it was 5.2 s: Xcode gives the app `DYLD_INSERT_LIBRARIES`, children inherit it, and every
Homebrew tool a `.zshrc` runs (`brew`, `fnm`, `starship`, `zoxide`, …) loads the debugger's libraries
(`/bin/zsh` itself, under SIP, doesn't). Debug builds' first-send timings are not the release's. `DYLD_*` is left
alone on purpose, so a child can still be debugged that way.

## Replaces / alternatives considered

- Reading the shell's `PATH` at launch, so the first send doesn't wait: breaks principle 1 (viewing spawns
  nothing).
- Stripping `DYLD_*` from children: only helps Debug builds; rejected, kept for debugging children.
