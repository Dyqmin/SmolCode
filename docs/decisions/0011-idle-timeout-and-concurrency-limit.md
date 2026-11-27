---
number: 0011
title: Idle timeout and concurrency limit of 4
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/process-lifecycle.md, docs/product/requirements.md]
---
## Decision

- Idle Runners are stopped after a few minutes (configurable). Resuming is cheap.
- At most 4 Sessions run at once by default (configurable). At the limit, starting another stops the least
  recently used idle one. A Session that is working or needs the user is never stopped automatically.
- Switching Workspaces offers to stop idle processes in the Workspace being left.

## Why

- Processes cost 100–250 MB each; idle ones give nothing back.
- Resuming a Session doesn't affect the server-side prompt cache, so stopping is not a cost penalty; the
  Cache ring shows warmth independently of process state.

## Replaces / alternatives considered

- **No limit**: rejected; recreates the official app's problem.
- **Hard cap that refuses to start**: rejected; evicting an idle LRU Session is less disruptive.
