---
number: 0204
title: New worktrees go in the repo's .claude/worktrees, named after the task; the Files panel leaves that folder out
status: proposed
date: 2026-12-24
decided-by: Claude (place decided by @Dyqmin)
affects: [docs/architecture/workspaces.md, docs/architecture/files.md, docs/architecture/overview.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/review-notes.md]
---
## Decision

Replaces the place and names of ADR 0060's worktrees, and where ADR 0061's list comes from. The rest of both stays.

- **Place:** `<repo>/.claude/worktrees/<name>`, as the desktop app and `claude --worktree` do. From a Session that is in a
  worktree itself, the new one goes beside it, in the main checkout.
- **Name:** the first telling words of the first prompt (at most four, plain ASCII), else the branch it starts from, then six
  characters of the Session's ID: `fix-login-redirect-3f2a1b`, on branch `appname/<name>`. The ID keeps a removed
  worktree's name from coming back, which would tie its old Session to the new folder.
- **Hidden from git** by `.claude/worktrees/` in the repository's `info/exclude`, added before the first worktree unless a
  line there covers it. No tracked file changes.
- **The Files panel shows a Session's own checkout only:** `.claude/worktrees` is left out of the tree, Find in Files, the
  folder watcher, git's marks and the untracked list, whatever git's rules say. A Session in a worktree sees that one's files.
- **Show in Finder, Open in Editor, Copy Path** for a Session's folder (its row's menu, the Session menu) and for each row of
  Session ▸ Worktrees…. The editors are the installed ones of a list (`CodeEditor.all`); no setting.
- **The list** holds the worktrees the app made: their paths are kept in the app's defaults (`madeWorktrees`), since the
  folder is shared with other apps. Those in the support folder stay there and stay listed. A path that's gone is skipped.
- **Switching a folder's branch** is no longer refused because a Session runs in a worktree inside that folder.
- The app copies no dependencies or local files into a worktree, cleans none up and reminds of none.

## Why

@Dyqmin couldn't find worktrees in Application Support, and wants one place for all of Claude's. ADR 0060 kept them out of
the repo because they would show as untracked files; the exclude line solves that.

## Replaces / alternatives considered

- **Listing everything in `.claude/worktrees`:** offers to remove what other apps made. The Repo dashboard (roadmap) will
  list those, marked.
- **Telling ours by the branch's prefix:** Claude often switches a worktree to a branch of its own.
- **Random names**, like the desktop app's: say nothing in Finder or a branch list. The cost: words of the prompt are in the
  branch's name, which shows if it's pushed.
- **Moving the old worktrees:** their Sessions' transcripts are filed under the old path.
