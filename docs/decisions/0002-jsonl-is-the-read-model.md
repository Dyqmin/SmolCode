---
number: 0002
title: JSONL is the read model; the app never writes it
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/overview.md, docs/architecture/cli-facts.md, CLAUDE.md]
---
## Decision

The transcript files Claude Code writes to `~/.claude/projects/<encoded-cwd>/<session-id>.jsonl` are the
Read model. Everything the app shows about a Session's content is derived from them. The app never writes,
moves, truncates or deletes anything under `~/.claude`.

Decoding is lenient: unknown entry types become an "unsupported" row with the raw JSON kept for a debug
view, never a decode failure.

## Why

- The CLI already persists every Session; a second store would drift.
- Read-only access means the app can never corrupt a Session the CLI relies on.
- The format is undocumented and changes between versions (25 CLI versions seen in local transcripts, 26
  entry types; see [cli-facts](../architecture/cli-facts.md)), so leniency is required.

Findings that shape the reader (CLI 2.1.332):
- `api-request`, `api-request-blob` and `api-request-shape` lines are ~30% of bytes and single lines reach
  ~2 MB; the reader must skip them cheaply without full decoding.
- Titles (`custom-title`, `ai-title`, `agent-name`) and `last-prompt` are appended throughout the file, so
  metadata needs a tail read as well as the head.
- One API message spans several `assistant` lines (one per content block) sharing `message.id`.

## Replaces / alternatives considered

- **Our own transcript store**, fed from the stream: rejected; misses Sessions run in a plain terminal and
  duplicates data.
- **Parsing terminal output**: rejected; fragile and lossy.
