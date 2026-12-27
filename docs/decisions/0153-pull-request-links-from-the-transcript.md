---
number: 0153
title: Pull request links get a PR glyph from the transcript alone, with a directory the PR App tools will fill
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): titles come from GitHub (ADR 0177).

## Decision

The cheap half of the desktop app's PR links, built so the PR App tools (the desktop app's `ccd_pr`, still to be
ported on ADR 0142's base) only have to add data:

- **Read:** `pr-link` lines become `EntryMetadata.pullRequest` (`PullRequestRef`: repository, number, URL), and
  the outline keeps the Session's PRs in order (`TranscriptOutlineBuilder.pullRequests`,
  `TranscriptModel.pullRequests`). `PullRequests.ref` reads a GitHub (`/pull/<n>`) or GitLab
  (`/-/merge_requests/<n>`) URL.
- **Shown:** a link in a reply that is a PR gets the PR glyph (`arrow.triangle.pull`, purple) before it, and a
  bare URL reads "repo#N". No title: nothing in the transcript has one.
- **Ready for titles:** `PullRequestDirectory.shared` holds what's known per PR URL. The transcript adds refs
  (`note`); the PR tools will call `update(_:title:state:)`, which bumps `version`. That version is part of
  `ReplyTextStyle`, the reply text's cache key, so every reply's link to that PR then reads
  "repo#N · title" with no other change.

No process, no network: viewing still spawns nothing (principle 1).

## Why

A title needs the forge, and asking GitHub is the PR tools' job (bound PR, CI status). Doing that just for link
titles would add GitHub access twice. The glyph and the Session's PR list come free from the JSONL now.

## Alternatives considered

- **Fetch titles with `gh` now:** a process per link while viewing, and a second GitHub path to merge with the
  PR tools later.
- **Decorate only the Session's own PRs (`pr-link`):** the desktop app marks the PR links Claude writes, which
  are nearly always the Session's PR anyway; a link to another PR is still a PR.
