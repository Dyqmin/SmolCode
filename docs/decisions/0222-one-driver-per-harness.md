---
number: 0222
title: What differs between harnesses is behind one driver per harness, and shared code never asks which one it has
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/overview.md, docs/product/glossary.md, docs/product/roadmap.md]
---
## Context

ADR 0213 put the live events and the file formats behind shared types. The layer above, AppUI, wasn't covered: Codex came in as checks
(`isCodex(id)`, `harness(of:)`) in code written for Claude Code, about 50 lines in 11 shared files.

- Claude Code is what happens when nobody checks. A third harness (ACP, roadmap) would get its behaviour wherever a check is missing.
- `isCodex` knows only Sessions opened or started since the app launched, `harness(of:)` also asks the index, so the two can disagree.
- Sending and starting exist twice (`send` and `sendToCodex`, `ensureRuntime` and `codexRuntime`), and a fix can miss one of them.

## Decision

- **One `HarnessDriver` per harness, in AppUI:** `ClaudeDriver` and `CodexDriver`, in a registry keyed by `Harness`. Claude Code's code moves into
  its driver too; it isn't the default the other one departs from.
- **The driver answers what differs:**
  - its features, modes, models and efforts, with their texts, and what a pick does;
  - what a child, a fork or a side chat takes over from its parent;
  - making the Runner, and the launch (new, resume, fork, rewind);
  - where a rewind or a fork cuts, or why it can't, in words for the user;
  - which file a Session's transcript is in.
- **AppModel keeps what is the same:** one send, one start, drafts, notes from nested Sessions, the transcript, the error texts' place.
- **A driver keeps its own state** (Codex's threads, picks and catalog; Claude's wanted modes, models and catalogs). It reaches the app through a
  narrow protocol, not through `AppModel`, so it can be tested alone and doesn't become `AppModel` in another file.
- **`HarnessFeatures` says what a harness has** (slash commands, the terminal, the context bar, restoring files, a mode change during a turn, …).
  It's known without a process. `StrategyCapabilities` stays what it is: what a Runner can do.
- **The protocol has no default implementations.** A new harness doesn't compile until it has answered everything.
- **A Session's harness has one source,** `harness(of:)`: the draft's pick, else the index, remembered after the first read, as views ask on every
  render. `isCodex` goes away.
- **Only the registry, the harness picker, and names and logos** may name a harness in AppUI's shared code. A test looks for others.

Nothing changes for the user, and what the app has stored stays readable under the same keys.

## Steps

Each is its own commit, builds, and leaves the app working:

1. One source for a Session's harness. Done 2026-12-26.
2. `HarnessFeatures` in place of the checks that hide or show something. Done 2026-12-26.
3. Modes, models and efforts, with their picks. Done 2026-12-26.
4. Runner, launch and send: the two flows become one. Done 2026-12-26.
5. Rewind, forks, side chats and nested Sessions. Then the test for leftover checks. Done 2026-12-26.

The refused Codex requests, commands and the context bar (roadmap) come after it.

## Alternatives considered

- **Leaving the checks and being careful:** every feature on Codex's list adds more, and a third harness makes each one a three-way choice.
- **A `switch` over `Harness` everywhere:** the compiler would find the gaps, but a harness would still be spread over 11 files.
- **Only more `StrategyCapabilities`:** they belong to a Runner, which a Session that isn't running may not have, and they can't hold behaviour.
- **Putting it all in the Runner:** picks, drafts and forks exist before a Runner does, and Runners can't depend on AppUI's types.
- **A subclass of `SessionRuntime` per harness:** the runtime is about a running process and already doesn't know the harness, except for
  `RunnerEvent.claude`.
- **Everything in one change:** too large to review, and a regression would be hard to place.
