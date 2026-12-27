---
number: 0061
title: The app's worktrees are listed from their folder, with what removing each would lose
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/workspaces.md, docs/architecture/overview.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/review-notes.md]
---
**Changed since** (noted 2026-12-28): the list comes from the paths kept in the app's defaults, not from one folder (ADR 0204).

## Decision

Follows ADR 0060, which left worktrees behind. **Session ▸ Worktrees…** opens a sheet listing every worktree
the app made:

- **The list is the `Worktrees/` folder.** Nothing new is stored: each subfolder is one entry
  (`AppWorktree.list`). Its repo and branch are read from its `.git` file and `HEAD` (no process). A folder
  whose repo moved or was deleted is still listed, as "Not a worktree any more", so it can be cleaned up.
- **Each row shows** repo · branch, its Session (matched by cwd), Running, changed files (untracked
  included, `git status --porcelain`) and commits only on its branch (`git rev-list <branch> --not
  --branches` minus itself). Git runs only while the sheet opens, once per worktree.
- **Open** selects the Session. **Remove…** runs `git worktree remove` from the main repo, then
  `git branch -d` on its branch: the branch is deleted only when no commit would be lost, otherwise it's kept
  and the sheet says how to delete it. With changed files it asks first and removes with `--force`. Disabled
  while the Session runs. A broken entry's folder is just deleted.
- **The Session card** shows a worktree Session's folder as "<repo> (worktree)".

## Why

- @Dyqmin asked to track the worktrees that weren't removed.
- Deriving the list from the folder can't drift: a worktree removed by hand simply disappears, and nothing
  else has to be migrated.
- Showing uncommitted changes and branch-only commits before removing, and keeping unmerged branches,
  protects work done in a worktree.

## Replaces / alternatives considered

- **A table in the index** (Session → worktree): needs keeping in sync with git and the disk; the folder
  already has it all.
- **Removing worktrees automatically** when a Session goes quiet: risks losing work; a list with explicit
  removal comes first.
- **Listing every worktree of every repo** (`git worktree list`): includes ones the user made, which the
  app shouldn't offer to delete.
