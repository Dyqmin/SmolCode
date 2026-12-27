---
number: 0008
title: Headless Strategy via stream-json (Milestone 2)
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/roadmap.md]
---
**Changed since** (noted 2026-12-28): headless is the default Strategy (ADR 0027), and approvals go over the control channel, not through an MCP tool or a hook (ADR 0028).

## Decision

In Milestone 2 add a headless Strategy:
`claude -p --resume <id> --input-format stream-json --output-format stream-json --verbose`
(plus `--include-partial-messages` for deltas). Capabilities: `streamingDeltas`, `nativeApprovals`,
`nativeComposer`.

- Stream events render as ephemeral in-flight state, replaced by the persisted JSONL entry when it lands.
  Match by `uuid`: verified that stream `user`/`assistant` uuids equal the JSONL uuids. Never render twice.
- Approvals via `--permission-prompt-tool` (an MCP tool the app provides) or a PreToolUse hook.
  `--permission-prompt-tool` is accepted by CLI 2.1.332 but hidden from `--help`; the related
  `--permission-prompts host|none` flag is documented.
- stdin must always be connected explicitly (text mode waits 3 s for stdin otherwise).
- Custom slash commands and skills expand when sent as message text in `-p` (verified).
- Unknown `/x` goes to the terminal fallback; the init event lists `slash_commands` and
  `terminal_slash_commands` to decide.

Details in [cli-facts](../architecture/cli-facts.md).

## Why

- Enables native composer, native approvals and streaming text.
- Default for API-key users, where interactive vs programmatic billing makes no difference.

## Replaces / alternatives considered

- **Agent SDK in-process**: rejected; same CLI underneath, adds a runtime.
- **Hidden PTY**: rejected, ADR 0009.
