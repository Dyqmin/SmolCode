---
number: 0012
title: Memory budget for the app process; claude processes monitored, not capped
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/architecture/process-lifecycle.md, docs/product/requirements.md]
---
## Decision

- App process target: ~80 MB in normal use (100+ Sessions indexed, one long transcript open), ~150 MB worst
  case with terminal views open. First measure an empty SwiftUI window, then set caps as baseline + margin.
- Measure physical footprint (`phys_footprint` via `task_info`), not RSS.
- Enforce with XCTest performance tests using `XCTMemoryMetric`: launch, open a huge transcript, switch
  Workspaces, spawn/kill cycles leaving zero marked processes.
- `claude` processes are not capped (we can't control their cost) but every spawn and exit is monitored;
  a debug view (module Diagnostics) shows app footprint plus each Session's process group (age, footprint).

## Why

Low memory is the product's reason to exist; it has to be measured continuously, not asserted.

## Replaces / alternatives considered

- **Capping claude processes**: rejected; killing a working agent for memory is worse than the cost.
- **RSS-based measurement**: rejected; misleading with shared and compressed pages.
