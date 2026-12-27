---
number: 0177
title: Sessions know their pull requests, with titles and states from GitHub through gh's token, asked on events only
status: accepted
date: 2026-12-18
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/architecture/overview.md, docs/architecture/cli-facts.md, docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/runners.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
## Decision

Amends ADR 0153 ("no process, no network": titles now come from GitHub).

Each Session knows its pull requests, like the desktop app's, and the sidebar shows them: a PR glyph in the state's
colour after the title, the count when there's more than one, and on hover a list (title, state, `repo #N`, lines
added and removed; a click opens the PR). Reply links to a PR read "repo#N · title" (ADR 0153).

- **Which PRs** (@Dyqmin chose both sources, as the desktop app does):
  - `link`: the Session's own `pr-link` lines. A fork's copies of its parent's lines are the parent's: the desktop
    app's forks keep the parent's `sessionId` on them (skipped by the indexer), a CLI fork rewrites it (a link an
    older member of the family has at the same time is left out by the query).
  - `branch`: PRs whose head is a branch the Session's own lines were on (`gitBranch`), in its folder's `origin`
    and in the repositories of its linked PRs. Not the repository's default branch; the head must be that
    repository's or the `origin`'s (not a stranger's fork with the same branch name); not closed before the
    Session began.
- **The index** (`v20-pull-requests`): `session.branches`, `session_pr` (sessionId, url, repository, number, source,
  seenAt) and `pull_request` (url, state, fetchedAt, GitHub's answer as JSON). Sessions read before the migration
  catch up from `session.prOffset` on the idle pass, reading the lines once without applying anything else again
  (a full re-read would bring old blocked next steps back, v19).
- **Asking GitHub** (Git module): `GhAuth` borrows `gh`'s token (`gh auth token --hostname <host>`, once per account
  and app run, kept in memory only), and `GitHubClient` sends one GraphQL request for up to 40 repositories
  (title, state, draft, +/−, branches, review decision, mergeability, the head commit's checks). A repository the
  active account can't see is asked again with gh's other accounts (`gh auth status --json hosts`), and which
  account sees an owner is remembered for the run. GitHub and GitHub Enterprise; GitLab links keep the glyph only.
- **When** (@Dyqmin: on events, no timer): the app becoming active (when the last refresh is over 3 minutes old),
  a Session's turn ending (its PRs and branches, whatever their age), and a PR showing up (asked once, by itself).
  A refresh asks only about open or never-answered PRs (on activation, not those answered in the last 2 minutes)
  and branches of Sessions active in the last 14 days (each at most every 30 minutes, unless its Session just
  ended a turn). Merged and closed PRs aren't asked again. Nothing runs while nothing happens (ADR 0173).
- Without `gh`, signed out, or rate limited, the glyphs still show (gray until answered) and the hover list says why.

**Codex** (added 2026-12-26, was ADR 0217) writes no `pr-link` lines, and its file names only the branch its thread started on. So:

- **`link`:** a successful command with `gh pr create` whose output has a PR's URL on a line of its own, which is how `gh` prints it. Files read
  before are caught up (`v26-codex-pull-requests`). A fork doesn't get its parent's: those lines carry the parent's thread ID.
- **`branch`:** the branch checked out in the Session's folder is added to `session.branches` when a turn ends in the app, and when `get_status`
  is called (ADR 0178).

**The hover card** (added 2026-12-18, was ADR 0179) is no popover:

- **No arrow:** the card is a borderless child panel of the window (`hoverCard(isPresented:rows:card:)`,
  `HoverCardAnchorView`). It starts just right of the sidebar, and its first row is level with the hovered row,
  like the desktop app's. It stays on screen, moves with the window and hides when the app is inactive.
- **Look:** the raised panel (`raisedPanel`, radius 22, the ink raised shade and edge, glass on the system surface).
  The window draws the shadow, since a SwiftUI shadow would cover the badge and take its hover. The card is 352 pt
  wide, with 8 pt padding. Rows have radius 14 and a wash on hover. Each row shows the title (13 pt, regular), then
  the state's glyph and name · `repo #N` · `+N −M` (12 pt).
- **Numbers verbatim:** PR numbers and line counts are written as they are ("#26428"); SwiftUI's localized
  `Text` had shown "#26,428".
- The card takes the first click (a row opens in the browser), then closes so it doesn't come back with the app.

## Why

The desktop app does exactly this (read from its Session store and code): per-Session `prs` bound from `pr-link`
lines and from the branches it worked on, statuses from one GraphQL batch with `gh auth token`'s token, polled while
a window has focus. A Session's PR and its state are what you check before resuming it; the titles were the half
ADR 0153 left for this port.

**Processes while viewing:** `gh auth token` is the one short process that can now run while nothing is being run,
at most once per gh account per app run, only when there's a PR or a recent branch to ask about. Principle 1 is
about `claude` processes; the Files panel already runs `git` while viewing. The asks themselves are HTTP.

Dominik compared ours with the desktop app's: the popover's arrow pointing at the Session and the bold, cramped
rows read worse than the desktop app's plain card.

## Alternatives considered

- **`pr-link` only:** no per-branch ask, but a PR you opened from a terminal for the Session's branch never shows.
- **A timer while a window has focus** (the desktop app's): fresher states, at the cost of a wakeup that ADR 0173
  just removed. Events catch what matters: you come back to the app, or a turn that may have changed a PR ends.
- **`gh pr view` per PR:** a process per PR and per refresh. One token and one HTTP request do all of them.
- **Reading gh's token from the keychain:** no process, but macOS asks the user to allow it, again after updates.
- **A full re-read for the migration:** simpler, but it brings back old blocked next steps (v19's reason).
- **For Codex, only the branch:** misses a PR in another repository than the folder's `origin`, or one opened from a worktree Codex made itself.
  **Only `gh pr create`:** misses a PR opened in the browser, or by a script or another tool.
- **For Codex, any PR URL in a command's output:** `gh pr list` or a log would bind other people's PRs.
- **A popover without its arrow:** `NSPopover` only offers that through private API.
- **The hover card as an overlay inside the window:** the sidebar's List clips it, so it can't reach past the sidebar.
