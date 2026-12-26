---
number: 0223
title: One registry knows the harnesses, and a driver asks the app through a read-only context and tells it things as events
status: proposed
date: 2026-12-26
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/runners.md, docs/architecture/overview.md, docs/product/roadmap.md]
---
## Context

ADR 0222 gave each harness a driver. After its first four steps, AppModel still held both drivers, both file watchers and the lookup of
a Session's harness, and it was the drivers' host through three protocols (`HarnessHost`, `ClaudeHost`, `CodexHost`). Every feature a driver
gained would have added a method to one of them.

## Decision

Builds on ADR 0222, which stays as it is except for the host protocols.

- **`HarnessRegistry` knows the harnesses:** the drivers, which one runs a Session, which are set up on this Mac, the one picked last, whose
  transcript a file is, and watching all their files. AppModel holds the registry and nothing per harness.
- **Drivers read the app through one protocol, `HarnessContext`,** and can change nothing through it. A draft's model moved into `ClaudeDriver`
  for this: it was the one thing a driver wrote.
- **They tell it things as a `HarnessEvent`:** lines were written, limits were learned, a login is needed. The app decides what that means.
  The cases name what happened, not a harness.
- **What the app must act on before going on is a return value, not an event.** A start returns `HarnessStarted` (the harness's ID for the Session,
  the file it goes on in), as the prompt may only be sent once the transcript has moved.
- **What every harness needs done is done once, by the app,** by asking for the feature: the branch is noted, Remote Control comes back, MCP is read.
- **Their code is in `AppUI/Harnesses`,** a folder per harness.
- **`HarnessContractTests` runs over every harness,** so a new one is tested without a line added.

## Not yet

- What's left of ADR 0222: the files, rewind, forks, side chats and nested Sessions still ask for Codex. The test for leftover checks comes with them.
- Features that are more than shown or hidden (restoring files, the terminal, Remote Control, plan mode, the context report, MCP) still run Claude
  Code's own code. Each becomes an optional part of the driver, when it's needed or touched.

## Alternatives considered

- **A host protocol per driver:** what 0222's steps had. They grow with every feature, and a test needs all of them.
- **Everything as events,** the start's result too: the order would depend on who handles them when, and the first prompt could go out while the
  old transcript shows.
- **A dictionary of drivers:** a missing one would show when the app runs. The `switch` in the registry doesn't compile without it.
- **Paths per harness in the registry instead of `AppPaths`:** `AppPaths` is what the app was launched with, and the index reads it too.
- **Splitting AppModel's other parts now** (side chats, MCP, the composer): worth doing, but it has nothing to do with harnesses.
