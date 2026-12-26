---
number: 0213
title: Codex is a second harness, with a live adapter and a file adapter of its own
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/codex-facts.md, docs/architecture/runners.md, docs/architecture/read-model.md, docs/product/glossary.md, docs/product/roadmap.md, CLAUDE.md]
---
## Decision

SmolCode runs and shows Codex Sessions next to Claude Code's. The program behind a Session is its **harness**.

- **Two adapters per harness.** A live one, a `ChatRunner` (`CodexRunner` over `codex app-server`), and one for its files
  (`CodexDecoder` for the rollout files). Viewing a Codex Session starts no process, as with Claude Code (ADR 0003).
- **They meet in shared types.** Live, both report `RunnerEvent`; from files, both give `EntryMetadata` and `TranscriptEntry`. What only
  one harness has stays behind its own case. What a step does is its `ToolKind`, with ACP's values, not its tool's name. Edits
  aren't there yet: Codex's still carry Claude Code's names and input shape (`Write`, `MultiEdit`), which the diffs read.
- **The app never writes to `~/.codex`** (or `$CODEX_HOME`), as with `~/.claude` (ADR 0002). Codex itself does, also when the app asks it to:
  starting a thread marks the folder as trusted in its `config.toml`.
- **A Session keeps its harness for good.** It's stored with the Session, not guessed from the file name.
- **Codex's thread ID is stored next to ours.** Codex picks it, and only once the thread starts, so a new Session begins under an ID of the
  app's. The file is found by thread ID, not by a stored path: a revert moves the thread to a new file.

## What is listed

Decided by @Dyqmin on 2026-12-26: every interactive Codex Session, also those started in the terminal or the Codex app. They follow the
Membership rule like Claude Code's (ADR 0128). Hidden:

- `codex exec` runs, like other Automated runs (ADR 0038);
- subagents and Codex's own reviewer, which have files of their own. The first `session_meta` tells them apart (`source`).

## Permission modes

Decided by @Dyqmin on 2026-12-26: three, sent with every turn, the reviewer always.

- **Manual:** `on-request`, `workspace-write`, no network, reviewer `user`. Codex edits files inside the folder (and the temp folders)
  without asking, unlike Claude Code in its Manual mode. The mode's description says so.
- **Auto:** the same, with reviewer `auto_review`: Codex's own reviewer answers instead of the user.
- **Bypass:** `never`, `danger-full-access`.

In Manual, a call to an MCP tool asks through an elicitation, which the app refuses today. It needs its card before this reaches `main`.

## Consequences

- `codex app-server` is marked experimental, so a Codex update can break it. Facts carry the version they were checked against.
- Codex can compress old rollout files to `.jsonl.zst`. That is off in 0.180.0; if it's switched on, those Sessions can't be read until
  the reader learns the format.
- A command can outlive its turn, and shows in the file only when it ends.

## Alternatives considered

- **ACP for both harnesses:** its servers for Claude Code and Codex are extra programs around the CLIs the app already drives. It comes
  later as a third adapter, for other agents (roadmap).
- **`codex exec` per turn:** not chosen; approvals and messages during a turn need the two-way connection of `app-server`.
- **Reading history through `app-server`** (`thread/list`, `thread/read`): it needs a running process to view anything.
- **Manual with a read-only sandbox**, so that every edit asks, like Claude Code: it works, but the model often gives up on an edit
  instead of asking.
