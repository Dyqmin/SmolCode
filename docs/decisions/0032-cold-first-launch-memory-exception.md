---
number: 0032
title: The first launch after install may exceed the launch memory cap
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/principles.md]
---
## Decision

The launch cap (40 MB) applies to every launch except the first one after install, which builds the whole
index. That launch measured +31 MB over the test baseline (the budget is 11 MB). The app does not change
the allocator (`MallocLargeCache=0` / `MallocSpaceEfficient=1`) to hide it. The `MemoryTests` cold-launch
scenario stays an expected failure, so a change in either direction shows up.

## Why

- After the full index, live allocations are under 2 MB. The rest is libmalloc's large-allocation cache,
  which holds freed memory and isn't released by `malloc_zone_pressure_relief`. The memory is reusable, not
  leaked, and the system reclaims it under pressure.
- It happens once per install. Every later launch measured +3 MB.
- Allocator settings change performance for the whole app to fix a number seen once.

## Replaces / alternatives considered

- **Ship `MallocLargeCache=0` via `LSEnvironment`**: measured +4 MB, but slows every large allocation for
  the app's lifetime.
- **Index the first launch in a helper process**: more processes and IPC for a one-time cost.
