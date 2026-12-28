---
number: 0232
title: Features own their state in stores and coordinators, and what only some harnesses have is an optional part of the driver
status: accepted
date: 2026-12-27
decided-by: "@Dyqmin"
affects: [docs/architecture/files.md, docs/architecture/overview.md, docs/architecture/runners.md, docs/architecture/read-model.md, docs/product/roadmap.md]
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
- **Extended 2026-12-28: the transcript's table is split the same way.** Its coordinator built rows, measured them and worked out what changed, beside
  its calls to the table. Each has an owner in `AppUI/Transcript/` now: `TranscriptRowBuilder` (the views of rows and what they do),
  `TranscriptRowHeights` (measured, stale and estimated heights, and the sizers), `TranscriptRowsUpdate` (a value: what a change of the end does to
  the rows), `TranscriptScrollPosition` (the end, and what the user reads) and `TranscriptResize` (what a change of width measures now, later or not
  at all). They're plain types, not stores: observing them would run SwiftUI updates while scrolling. The coordinator keeps the changes of rows and
  their order.
- **Extended 2026-12-28: a reply's text view too.** `AppUI/Reply/` has a file for each part of the text (style, builder, layout manager, cache,
  measuring, fade), which were types of their own already. The view itself also ran the fade's mask and the code cards' buttons; those are
  `ReplyFadeMask` and `ReplyCodeButtons` now.
- **Extended 2026-12-28: and the code view.** Its coordinator held folds, the diff, cards, marks, colours and scrolling, and each worked out the room
  between lines for itself. `CodeLineRoom` in `AppUI/Code/` owns that room now, and each of the others has an owner that asks it (files.md).
- **Extended 2026-12-28: and the composer.** Its view held the rules for the keys and for sending, untested. `ComposerInput` has the keys, the `/` Picker
  and the histories, and hands back what reaches past the composer; `ComposerSubmission` says what sending does; `ComposerWaiting` counts what waits, for
  the composer and the floating bar. The kinds of attachment stay apart, with no protocol over them: they differ in look, removal and format.
- **Extended 2026-12-28: and Codex's Runner.** `CodexApprovals` turns Codex's requests into the card's and the user's decisions into its answers,
  `CodexCommands` follows the running commands, and `CodexGoal` decides whether a goal goes on and why it ended. They're values without a process:
  `CodexRunner` sends, waits and tells the app. The turn, start and stop stay together in it, as each reads and changes the others' state.
- **Extended 2026-12-28: and the open transcript.** `TranscriptRowDecoder` reads what a row shows from its lines, `TranscriptVisibleRows` decides which
  rows show, and `ReplyChangedFiles` has the files each reply changed. Reading the file, publishing the rows and the cache of decoded ones stay together
  in `TranscriptModel`: their order is what loses no line and shows no stale row.
- **Extended 2026-12-28: and the Files tab.** `AppUI/Files/` has it. `FileTreeGitStatus` asks git about the tree's rows and `UntrackedLineCounts` counts
  the lines of new files. The tabs, their loading, the shown diff and git's list of changes stay together in `FilesModel`: each starts the next.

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
8. The remaining `AppModel` extensions. Plan mode and restoring files become parts of the driver when they're touched. Done 2026-12-27: the
   composer, `!` commands, Connectors, Accounts, side chats, goals, nested Sessions, plan mode (`planMode`), the terminal, Remote Control, plain
   shells, worktrees and changed files have owners. What still extends `AppModel` answers for the selected Session or the drivers.

## Alternatives considered

- **More `AppModel+Feature.swift` files:** shorter files, the same shared state.
- **The Composable Architecture, one state tree, a dependency container or an event bus:** a rewrite, or calls that can't be followed by reading.
- **All optional parts in one `capabilities` value:** a second place to look beside `connectors`, and nothing gained: the protocol already makes every
  driver say `nil`.
- **`RuntimeCoordinator` first,** as it's the largest gain: also the largest risk, and easier once usage, attention and drafts aren't in the way.
