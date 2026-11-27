---
number: 0031
title: Only one copy of the app runs at a time
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/process-lifecycle.md]
---
## Decision

At launch the app takes an exclusive `flock` on `~/Library/Application Support/AppName/instance.lock`
(`InstanceLock`, module Processes) and holds it until it exits. Only the copy holding the lock reaps and
audits. A second copy brings the first one to the front and quits; if it can't find it (different bundle
ID), it shows "already open" and never reaps, audits or offers "Audit Now".

The lock always lives in the standard support folder, even when tests pass other paths, because the audit
finds processes by Marker across the whole machine.

## Why

- The reaper treats every live Ledger entry as a crash leftover, and the audit kills every marked process
  with no live Runner. A second copy would kill the first copy's `claude` processes.
- `flock` is released by the kernel when the process exits or crashes, so the lock never goes stale. It is
  opened `O_CLOEXEC` so a spawned `claude` can't inherit it.

## Replaces / alternatives considered

- **`NSRunningApplication` by bundle ID only**: misses copies with another bundle ID and races at launch.
- **A PID file**: goes stale after a crash and needs its own start-time check.
- **Per-copy Ledgers and Markers**: the audit would still see the other copy's Markers as leaks.
