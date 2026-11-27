---
number: 0005
title: Unidirectional data flow (not two-way binding)
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/overview.md, docs/product/vision.md]
---
## Decision

State flows down from the JSONL (via the index) into the UI. Intents flow up to the process: a prompt on
stdin, keystrokes into the PTY, approval responses, SIGINT. The UI never mutates displayed state directly to
reflect an intent; it waits for the Read model to show the result. Ephemeral in-flight state (streaming
deltas) is replaced by the persisted entry when it lands.

## Why

- One source of truth: what is on screen is what the CLI recorded.
- Works the same for Sessions started elsewhere (terminal) and for every Strategy.
- Avoids divergence bugs inherent in two-way binding between UI and a process we don't control.

## Replaces / alternatives considered

- **Two-way binding / optimistic local model**: rejected; the CLI may reject, rewrite or reorder input
  (queues, slash command expansion, compaction).
