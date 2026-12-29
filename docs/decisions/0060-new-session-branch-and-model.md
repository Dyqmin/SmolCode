---
number: 0060
title: A new Session chooses its model and git branch (switch in place or a new worktree) in the composer
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/workspaces.md, docs/architecture/overview.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/review-notes.md]
---
**Changed since** (noted 2026-12-28): worktrees go in the repo's `.claude/worktrees`, named after the task (ADR 0204), and the folder and branch are picked on the new Session screen (ADR 0185).

## Decision

Extends ADR 0047 (the folder chip). Under a new Session's composer, next to the folder chip:

**Model chip** (trailing). The Picker of `/model`'s choices (`AppModel.modelChoices`). The choice is kept in
the draft and stored as the Session's model at the first prompt, so every launch passes `--model` (the same
store `/model` uses). The last pick is the next new Session's default. After the first prompt, `/model`
changes it.

**Branch chip** (only when the folder is in git). Shows the checked-out branch, read from `HEAD` (no process).
Opening it lists local branches, most recently committed first (`git for-each-ref`, one short process on
click). A **New worktree** switch sits above the list. At the first prompt (`AppModel.checkOutDraft`, before
anything is launched or filed):

- **Another branch, no worktree:** `git switch <branch>` in the folder. Refused when tracked files have
  changes (untracked files don't count: a switch keeps them) or while one of our Sessions runs in that repo.
  The refusal is shown in the banner and the prompt goes back to the composer.
- **New worktree:** `git worktree add -b appname/<id prefix> <support>/Worktrees/<repo>-<id prefix> <branch>`.
  The folder is untouched. The worktree becomes the Session's cwd (so its transcript lives under the
  worktree's project folder). The Session is filed under the repo's Section, as if started in the repo.

Git runs through a new `Git` module (`GitRepo`): `/usr/bin/git -C <root>`, `GIT_TERMINAL_PROMPT=0`,
`GIT_OPTIONAL_LOCKS=0`.

Extended 2026-12-29 (@Dyqmin's design): **the branch menu can also make a branch.** A search that names no branch offers "Create
<name>" (spaces become dashes; nothing is offered for a name git refuses). It starts from the repo's default branch (`origin`'s, else
`main` or `master`, else the checked-out one), which the row says, and is made at the first prompt: `git switch --no-track -c` in the folder,
with the same refusals as a switch, or as the new worktree's branch, which then keeps that name instead of `appname/<name>`.
The switch, now called Worktree, is a row of the environment card (ADR 0199).

## Why

- @Dyqmin asked for model and branch selection for new Sessions, and chose "both, with a worktree switch"
  over switching only in place or worktrees only.
- Picking the branch and model before the first message avoids a wasted first turn on the wrong one.
- A worktree is the safe choice when other Sessions or an editor use the folder. It also covers the core
  of "One-click worktrees" from the Later list.

## Replaces / alternatives considered

- **`claude --worktree`**: the CLI makes the worktree itself (inside the repo) and picks its path, so the app
  couldn't know the cwd, and so the transcript path, before the first line. Making it ourselves keeps the
  Read model predictable.
- **Worktrees inside the repo** (`.claude/worktrees/`, the CLI's place): they would show up as untracked
  files in the user's repo. They live in the app's support folder instead.
- **Switching with uncommitted changes** (git carries them over when it can): surprising when another
  Session is mid-task, so it's refused.

## Not done yet

- Removing worktrees: they stay until removed with `git worktree remove`. A cleanup for finished Sessions is
  a follow-up.
- Untracked local files (`.env`, `.claude/settings.local.json`) aren't copied into a new worktree.
