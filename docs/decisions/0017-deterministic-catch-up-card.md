---
number: 0017
title: Deterministic Catch-up card from last-seen offset
status: superseded by 0122
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/requirements.md, docs/architecture/cli-facts.md]
---
## Decision

When a Session opens, the Catch-up card ("Since you last looked") is built by reading from `lastSeenOffset`
to the end of the JSONL: files changed, commands run with pass/fail, last question or conclusion. No model
call.

Related Read model facts used by the Catch-up card and the Cache ring (see
[cli-facts](../architecture/cli-facts.md)): each `assistant` entry has `message.usage` with input, output,
cache-read and cache-creation tokens, and the cache TTL is recorded via
`usage.cache_creation.ephemeral_5m_input_tokens` / `ephemeral_1h_input_tokens`. Compaction is marked by a
`system` entry with `subtype: compact_boundary` and `compactMetadata`.

## Why

- Deterministic, instant, free, and works for Sessions run elsewhere.
- A model summary would cost tokens and could be wrong.

## Replaces / alternatives considered

- **LLM-generated summary**: rejected for cost, latency and trust. May be added later as opt-in.
- **Using the CLI's `away_summary` system entries**: may be shown when present, but they are not always
  written.
