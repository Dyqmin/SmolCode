---
number: 0217
title: Codex gets get_status; its Sessions' pull requests come from gh pr create and the branch checked out while it works
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0177, 0178 and 0215. A Codex Session gets `get_status`, with Claude's description and answers. Both harnesses now get the same
App tools (`AppModel.appTools(for:)`). As with the others, only Codex Sessions started from now on have it (ADR 0215).

The tool reads the Session's pull requests, and Codex Sessions hardly had any: Codex writes no `pr-link` lines, and its file names only the
branch its thread started on. So a branch and a PR made during the Session were unknown to the app. Now:

- **`link`:** a successful command with `gh pr create` whose output has a PR's URL on a line of its own, which is how `gh` prints it. Files read
  before are caught up (`v26-codex-pull-requests`). A fork doesn't get its parent's: those lines carry the parent's thread ID.
- **`branch`:** the branch checked out in the Session's folder is added to `session.branches` when a turn ends in the app, and when
  `get_status` is called. The rest is ADR 0177's lookup.

This also gives Codex Sessions the sidebar's PR badge for such PRs.

**Fresh, for Claude too:** `get_status` first indexes what the transcript has gained. The PR may be from the command just before the call, and a
Session that isn't open is otherwise read later.

## Alternatives considered

- **Only the branch:** misses a PR in another repository than the folder's `origin`, or one opened from a worktree Codex made itself.
- **Only `gh pr create`:** misses a PR opened in the browser, or by a script or another tool.
- **Any PR URL in a command's output:** `gh pr list` or a log would bind other people's PRs.
