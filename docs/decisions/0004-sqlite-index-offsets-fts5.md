---
number: 0004
title: SQLite (GRDB) index with offset-based incremental reading and FTS5
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/architecture/cli-facts.md]
---
## Decision

An SQLite index (GRDB, module SessionIndex) holds Session metadata, Workspaces and an FTS5 table over user
prompts. Indexing is lazy and incremental:

- Per Session store `readOffset` (how far the index has read) and `lastSeenOffset` (where the user last
  looked), plus size, mtime and inode.
- FSEvents on `~/.claude/projects`: read only new bytes; Sessions not on screen are just marked dirty and
  processed when opened.
- If size drops below `readOffset` or the inode changes, rescan that file.
- Metadata comes from a head read (cwd, first prompt, timestamps) **and** a tail read: titles and
  `last-prompt` are appended later (see [cli-facts](../architecture/cli-facts.md)). The first line is
  usually `session-owner`, not a prompt.
- The reader works line-by-line on bytes, holds back an incomplete trailing line, and skips `api-request*`
  lines (up to ~2 MB each) before JSON decoding.

Memory grows with what is visible, not with transcript length.

## Why

- Files are append-only, so offsets make live tailing O(new bytes).
- 1,250 local transcripts, p90 ~520 KB, max 34 MB: full rescans on every change are not acceptable.
- FTS5 powers prompt history search across all Sessions without a process.

## Replaces / alternatives considered

- **Re-read changed files fully**: rejected for large files.
- **Core Data / SwiftData**: rejected; less control over FTS5 and raw SQL.
- **Using `~/.claude/history.jsonl` as the prompt source**: it exists (display, pastedContents, timestamp,
  project, sessionId) but is incomplete; may be used to seed FTS, not as the source of truth.
