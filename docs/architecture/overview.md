# Architecture overview

```
              ~/.claude/projects/**/*.jsonl          (written only by claude)
                         │  FSEvents + offset reads
                         ▼
   ┌──────────── read side ─────────────┐
   │ ReadModel   lenient JSONL decoding │
   │ SessionIndex  SQLite (GRDB), FTS5, │
   │               Workspaces           │
   └──────────────┬─────────────────────┘
                  │ state flows down
                  ▼
   ┌──────────── UI (AppUI + Layouts) ──┐
   │ Layout file → Component registry   │
   │ sidebar · transcript · terminal ·  │
   │ composer · Picker                  │
   └──────────────┬─────────────────────┘
                  │ intents flow up (prompt, keystrokes, approval, SIGINT)
                  ▼
   ┌──────────── write side ────────────┐
   │ Runners    SessionRunner Strategies│
   │            session lock            │
   │ Processes  spawn, groups, Marker,  │
   │            Ledger, audit, reaper   │
   └──────────────┬─────────────────────┘
                  ▼
               claude  (PTY or stream-json)  ──► appends to the JSONL ──┐
                  ▲                                                     │
                  └─────────────────────── loop closes via the read side┘
```

## Read model

The JSONL transcripts are the single source of truth for what happened in a Session
([ADR 0002](../decisions/0002-jsonl-is-the-read-model.md)). The app derives a SQLite index from them
(sessions, offsets, prompts for FTS5) and stores only what Claude Code knows nothing about: Workspaces,
Sections, assignments, `lastSeenOffset`, and UI state. Details: [read-model](read-model.md).

## Write side

The app never edits transcripts. To change a Session it sends **intents** to a running `claude` through a
Runner: a prompt, keystrokes into the PTY, an approval response, or SIGINT. The effect comes back through
the JSONL like any other change. Details: [runners](runners.md), [process-lifecycle](process-lifecycle.md).

## Unidirectional flow

State flows down (JSONL → index → view models → views). Intents flow up (view → Runner → process). Nothing
binds a view directly to process state ([ADR 0005](../decisions/0005-unidirectional-data-flow.md)). The one
exception is ephemeral in-flight state in the headless Strategy (stream deltas). It's keyed by message
`uuid` and replaced by the persisted JSONL entry when that lands, so nothing renders twice.

## Modules

All code lives in the local Swift package `Packages/SmolCodeKit`
([ADR 0024](../decisions/0024-module-layout.md)). The Xcode app target links only `AppUI`.

| Module | Responsibility | Depends on | Doc |
|---|---|---|---|
| `AppCore` | Shared value types: `SessionID`, `AttentionState`, `StrategyCapabilities`, `RunnerState`, `JSONValue`, `AppIdentity`, `AppToolNames` | — | this file |
| `ReadModel` | JSONL reading, lenient decoding, offsets, rewrite detection | AppCore | [read-model](read-model.md) |
| `SessionIndex` | GRDB schema, incremental indexing, FTS5, Workspaces/Sections | AppCore, ReadModel, GRDB | [read-model](read-model.md), [workspaces](workspaces.md) |
| `Processes` | `posix_spawn`/`forkpty` wrapper, process groups, Marker, Ledger, audit, reaper | AppCore | [process-lifecycle](process-lifecycle.md) |
| `Runners` | `SessionRunner`, Strategies, session lock, Runner-owned terminal view, App tools (`AppToolRegistry`) | AppCore, Processes, SwiftTerm | [runners](runners.md) |
| `CommandSystem` | Command registry, discovery of commands, skills and plugins | AppCore | [commands](commands.md) |
| `Layouts` | Component registry, Layout files, theme tokens, the spring | AppCore | [layouts](layouts.md) |
| `Diagnostics` | Physical footprint, process view data | AppCore, Processes | [process-lifecycle](process-lifecycle.md) |
| `Git` | A new Session's branch: `HEAD` read from files, branch list, switch, worktrees and the app's worktree list (`git` as a short process, ADRs 0060, 0061, 0204); a folder's `origin`; pull request status from GitHub (`GitHubClient`, GraphQL with `gh`'s token, ADR 0177) | — | [workspaces](workspaces.md), [read-model](read-model.md) |
| `Dictation` | The composer's mic: recording, speech engines (Parakeet via FluidAudio, Apple), text cleanup (ADR 0062) | FluidAudio | [dictation](dictation.md) |
| `Files` | The Files panel's data: a folder's contents read from disk (ADR 0203), the fuzzy filter (unused since ADR 0145), reading a file and counting its lines, watching the folder (ADR 0112), content search with ripgrep (ADR 0118) | Git | [files](files.md) |
| `Highlighting` | Syntax highlighting: language detection, highlight spans by role (giallo, TextMate grammars, ADR 0111) | GialloFFI (Rust, `Rust/GialloFFI`) | [visual-design](../product/visual-design.md) |
| `AppUI` | App shell, components, view models, Picker, Chip; the harness drivers (`Harnesses/`, ADR 0223); in-app updates (`AppUpdater`, Sparkle, ADR 0127) | all of the above, Sparkle | [layouts](layouts.md), [commands](commands.md) |

Inside `AppUI` there are three kinds of owners ([ADR 0232](../decisions/0232-features-own-their-state.md)), in a folder per feature:

- **Stores** own a feature's state and every change to it: `WorkspaceStore`, `AttentionStore`, `AccountStore`, `DraftStore`, `UsageStore`,
  `SessionSelectionStore` (the selected Session and its open transcript), `ComposerStore`, `ShellCommandStore`, `CommandNotesStore`, `ConnectorStore`, `SideChatStore`, `ShellTerminalStore`, `ChangesStore`.
- **Coordinators** do work across several of them: `RuntimeCoordinator` (the one way to start a headless process; it and `TerminalCoordinator` share `SessionLifecycle`, ADR 0233), `PromptCoordinator`,
  `ForkCoordinator`, `RewindCoordinator`, `GoalCoordinator`, `NestedSessionCoordinator`, `PlanCoordinator`, `TerminalCoordinator`,
  `RemoteControlCoordinator`, `DraftCheckoutCoordinator`, `WorktreeCoordinator`, `CommandCoordinator` (what's typed, on its way to whoever does it).
  `RuntimeBindings` says what a Session's turns, goal and commands set off in the others.
- **Drivers** do what's particular to a harness ([adding a harness](adding-a-harness.md)).

`AppModel` puts them together and answers for the selected Session. A store or coordinator is given what it needs and never holds `AppModel`
(`FeatureOwnershipTests`). Work that waits takes its Session when it starts: a view
reads the selection before its `Task`, and the methods that send, run or stop something take a `SessionID`.

The dependency rule: modules depend downward only. `ReadModel` and `Processes` never import each other. Only
`AppUI` knows both the read side and the write side.

## Where things live on disk

| What | Path | Who writes |
|---|---|---|
| Transcripts | `~/.claude/projects/<encoded-cwd>/<id>.jsonl` | `claude` only |
| Live-session registry | `~/.claude/sessions/<pid>.json` | `claude` only |
| Index, Ledger, locks | `~/Library/Application Support/SmolCode/` | the app |
| User Layouts and theme | `~/Library/Application Support/SmolCode/Layouts/` | the user |
| Settings | UserDefaults, `com.dominikdonoch.SmolCode` | the app |
| Updater state, downloaded updates | the same UserDefaults (`SU…` keys), `~/Library/Caches/com.dominikdonoch.SmolCode/org.sparkle-project.Sparkle/` | Sparkle (ADR 0127) |

Nothing under `~/.claude` is ever written by the app. Facts about the CLI: [cli-facts](cli-facts.md).
A walkthrough of all of it in one page: [how-it-works](how-it-works.md).

An earlier build ran under the placeholder identity `AppName`. On launch, before any window or setting is
read, `LegacyIdentityMigration` (AppUI) moves `Application Support/AppName` to `SmolCode` if the new folder
doesn't exist yet, and copies the old bundle ID's settings once (existing keys win). The audit also matches
the old Marker. Old identities are listed in `AppIdentity` (ADR 0080).
