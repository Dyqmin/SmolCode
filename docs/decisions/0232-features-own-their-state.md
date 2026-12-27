---
number: 0232
title: Features own their state in stores and coordinators, and what only some harnesses have is an optional part of the driver
status: accepted
date: 2026-12-27
decided-by: "@Dyqmin"
affects: [docs/architecture/overview.md, docs/architecture/runners.md, docs/architecture/read-model.md, docs/product/roadmap.md]
---
## Context

ADRs 0222 and 0223 separated the harnesses. `AppModel` was left as it was: 2,021 lines and 28 more files that extend it. Any feature can read and
change any other's state, so a small change means reading unrelated code, and two changes at once meet in the same class.

It has caused a bug. `/usage` set one flag for the whole app, and its reply was filed under the login of the Session selected when it came. Switching
Sessions in between gave one Account's limits to another, and a `/usage` that failed left the flag set for the next local command's reply.

`HarnessFeatures` has a similar gap: `.contextReport`, `.remoteControl` and `.terminal` say a harness has something, while shared code did the work
with Claude Code's Runner. Setting the flag for another harness would have done nothing, without a word.

## Decision

- **Three kinds of types,** so it's clear where code goes:
  - a **store** owns a feature's observable state and every change to it (`UsageStore`);
  - a **coordinator** runs work that involves several of them;
  - a **driver** does what's particular to a harness (ADR 0222).
- **`AppModel` puts them together** and offers what needs the selected Session. It ends as the composition root and a thin facade.
- **A store or coordinator never holds `AppModel`.** It's given what it needs. `FeatureOwnershipTests` checks that, and that no further file extends
  `AppModel`.
- **Work that waits remembers whom it's for.** The Session, and its login, are taken when it starts, never read from the selection afterwards.
- **What a harness may have and must do something for is an optional part of its driver,** as Connectors are (ADR 0229): `contextReport`,
  `remoteControl`, `terminal`. Being there is what makes it available, so there's no flag beside it. `HarnessFeatures` keeps what is only a property
  (`.recordsBranch`, `.movesTranscripts`).
- **AppUI gets folders by feature** (`Application`, `Sessions`, `Runtime`, `Usage`, …), filled as code moves. No package per feature.

## Steps

Each builds and leaves the app working:

1. Standalone types out of `AppModel.swift`. Done 2026-12-27.
2. `UsageStore`, and `/usage` by Session. Done 2026-12-27.
3. The context report, Remote Control and the terminal as optional parts. Done 2026-12-27.
4. `WorkspaceStore` and `AttentionStore`. Done 2026-12-27.
5. Drafts (`DraftStore`) and their Git checkout (`DraftCheckoutCoordinator`: it runs `git` and asks where other Sessions run). Done 2026-12-27.
6. `RuntimeCoordinator` in place of `ensureRuntime`. What must happen in order stays one sequence (ADR 0223); two starts of a Session at once
   become one. Tests for that come first. Done 2026-12-27.
7. Prompts, forks and rewinds (`PromptCoordinator`, `ForkCoordinator`, `RewindCoordinator`). Restoring files is a part of the driver
   (`fileRestore`). Done 2026-12-27.
8. The remaining `AppModel` extensions. Plan mode and restoring files become parts of the driver when they're touched.
   Done 2026-12-27: what waits in the composer (`ComposerStore`), `!` commands (`ShellCommandStore`: they run processes), Connectors
   (`ConnectorStore`), Accounts (`AccountStore`), side chats
   (`SideChatStore`), goals (`GoalCoordinator`), nested Sessions
   (`NestedSessionCoordinator`), the terminal, Remote Control, plan mode (the driver's `planMode`), plain shells, worktrees.

## Alternatives considered

- **More `AppModel+Feature.swift` files:** shorter files, the same shared state.
- **The Composable Architecture, one state tree, a dependency container or an event bus:** a rewrite, or calls that can't be followed by reading.
- **All optional parts in one `capabilities` value:** a second place to look beside `connectors`, and nothing gained: the protocol already makes every
  driver say `nil`.
- **`RuntimeCoordinator` first,** as it's the largest gain: also the largest risk, and easier once usage, attention and drafts aren't in the way.
