---
number: 0012
title: Memory budget for the app process; claude processes monitored, not capped
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/architecture/process-lifecycle.md, docs/product/requirements.md, docs/architecture/read-model.md]
---
## Decision

- App process target: ~80 MB in normal use (100+ Sessions indexed, one long transcript open), ~150 MB worst
  case with terminal views open. First measure an empty SwiftUI window, then set caps as baseline + margin.
- Measure physical footprint (`phys_footprint` via `task_info`), not RSS.
- Enforce with XCTest performance tests using `XCTMemoryMetric`: launch, open a huge transcript, switch
  Workspaces, spawn/kill cycles leaving zero marked processes.
- `claude` processes are not capped (we can't control their cost) but every spawn and exit is monitored;
  a debug view (module Diagnostics) shows app footprint plus each Session's process group (age, footprint).

**The first launch after install may exceed the launch cap** (added 2026-11-27, was ADR 0032). The cap (40 MB) applies to every other launch; the first one
builds the whole index, and measured +31 MB over the test baseline (the budget is 11 MB). The app does not change the allocator
(`MallocLargeCache=0` / `MallocSpaceEfficient=1`) to hide it. The `MemoryTests` cold-launch scenario stays an expected failure, so a change in
either direction shows up.

**The first launch stays in the cap too** (2026-12-28, ends the exception above). The index feeds a file's metadata on as it is read instead of
collecting it first: the first launch went from +39 to +8.5 MB over the test baseline (Debug, same machine), so the scenario is held to the
11 MB budget like the others.

**Recent Session outlines** (added 2026-12-28). Keep at most eight closed outlines within an estimated
16 MiB, inside the existing app budget. Charge for the builder's collection capacities, nested steps and
strings. Transcript length is a poor proxy because a large tool result leaves only an offset in the outline.
A Session takes its outline back on open so the cache holds no second copy as it grows.
In front of it, at most six whole transcripts are kept, within 8 MiB of outlines and decoded rows, each with up to 60 rows and
1 MiB of what it decoded last (added 2026-12-29, ADR 0237): 87 MB instead of 85 after 40 switches through 20 Sessions. Six heavy ones (20 KB tool
results, images, long Markdown) hold 9 MB; with the 60 rows alone as their limit it would be about 21 (`testRecentHeavyTranscriptsStayWithinTheirBudget`).

## Why

Low memory is the product's reason to exist; it has to be measured continuously, not asserted.

For the first launch:

- After the full index, live allocations are under 2 MB. The rest is libmalloc's large-allocation cache,
  which holds freed memory and isn't released by `malloc_zone_pressure_relief`. The memory is reusable, not
  leaked, and the system reclaims it under pressure.
- It happens once per install. Every later launch measured +3 MB.
- Allocator settings change performance for the whole app to fix a number seen once.

## Replaces / alternatives considered

- **Capping claude processes**: rejected; killing a working agent for memory is worse than the cost.
- **RSS-based measurement**: rejected; misleading with shared and compressed pages.
- **Ship `MallocLargeCache=0` via `LSEnvironment`**: measured +4 MB, but slows every large allocation for
  the app's lifetime.
- **Index the first launch in a helper process**: more processes and IPC for a one-time cost.
