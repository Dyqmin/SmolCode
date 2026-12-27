---
number: 0178
title: get_status, the first PR App tool, answers from the app's PR cache after asking GitHub; App tool handlers are async
status: accepted
date: 2026-12-18
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
## Decision

The PR App tools' server `<app>_pr` (ADR 0142's base) starts with **`get_status`**, the port of the desktop app's
`ccd_pr` `get_status`, the one PR tool with real calls in our transcripts (59; `bind_pr` and `set_monitor` 0).

- **Definition:** from the desktop app's (`scripts/desktop-tool get_status`, CLI 2.1.330), every rule carried over in
  our words: it reads the PR bound to this Session and the others bound to it (number, url, state, branches, check
  counts and failing checks' names, review decision, mergeability); it's served from the app's cache; use it after
  `gh pr create` instead of polling `gh pr checks`. Our description adds how a PR gets bound (ADR 0177).
- **Dropped, as we have no such feature:** the `session_id` input (another Session's PR, an id from a session list
  tool we don't have) and the CI monitor's switches (`auto_fix`, `auto_merge`, `auto_archive_on_close`: no
  `set_monitor`).
- **Answer:** the desktop app's shape (`bound`, `pr` {number, url, repo, host, title, state, draft, base, head},
  `checks` {available, passing, failing, pending, skipped, cancelled, failingChecks}, `reviewDecision`, `mergeable`,
  `mergeStateStatus`, `mergeQueue`, `otherBoundPrs` with a one-word `checks`). The bound PR is the newest open one,
  else the newest. Not bound: `bound: false` and how a PR gets bound; GitHub not answering: `checks.available: false`
  and why.
- **Fresh, like a polled cache:** the call first refreshes the Session's PRs and branches (`PullRequestsModel.refreshNow`),
  then answers. For that, **App tool handlers are async**: `AppTool.handler` and `AppToolRegistry.respond` are
  `async`, and the Runner answers an `mcp_message` when its tool is done (answers may come in another order than the
  requests; the CLI matches them by request id).
- Approval `automatic` (it changes nothing), not always loaded (behind ToolSearch, as the desktop app's).

**Codex** (added 2026-12-26, was ADR 0217) gets `get_status` with the same description and answers; how its Sessions' PRs are found is in ADR 0177.

**Fresh, for every harness:** `get_status` first indexes what the transcript has gained. The PR may be from the command just before the call, and a
Session that isn't open is otherwise read later.

## Why

The desktop app's cache is fresh because it polls while focused; ours asks on events (ADR 0177), so the tool asks
itself. Without the refresh, a call right after `gh pr create` would see no checks.

## Alternatives considered

- **Answer from the cache only:** stale checks for exactly the call the description recommends.
- **`bind_pr` now too:** no real calls of the desktop app's to learn from, and it needs an approval flow for a tool
  that changes app state. Later, with `set_monitor`.
