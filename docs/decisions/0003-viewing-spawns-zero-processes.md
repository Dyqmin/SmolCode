---
number: 0003
title: Viewing spawns zero processes
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/vision.md, docs/product/principles.md, docs/architecture/overview.md, docs/architecture/runners.md]
---
## Decision

Browsing any number of Sessions, transcripts and Workspaces starts no `claude` process. A process exists only
while a Session is actively being run by a Runner. Opening the terminal of a view-only Session spawns on
demand, and the UI makes that visible.

## Why

This is the core problem with the official desktop app: every Session keeps a 100–250 MB process alive and a
Session can't even be viewed without one. The Read model (ADR 0002) makes viewing possible from files alone.

## Replaces / alternatives considered

- **Keep processes warm for fast resume**: rejected; resuming is cheap and doesn't affect the server-side
  prompt cache (see ADR 0011).
- **Spawn on open, kill on close**: rejected; opening a Session to read it must stay free.
