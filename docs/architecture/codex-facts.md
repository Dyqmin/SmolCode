# Codex facts

Verified facts about the `codex` CLI, for the Codex trial (roadmap). Like [cli-facts](cli-facts.md): each fact names the
version it was checked against.

- **Verified against:** codex-cli **0.180.0**, macOS 27.2.1, 2026-12-26, ChatGPT login.
- **Method:** four small real turns in a scratch repo (three through `codex app-server`, one through `codex exec`), and the
  types from `codex app-server generate-ts --experimental`. The probe threads were deleted.

## Transcript files

- `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<local time>-<thread id>.jsonl` (default `~/.codex`). Written by Codex only.
- A line is `{"timestamp", "type", "payload"}`. `session_meta` comes first: `id`, `cwd`, `cli_version`, `source`,
  `originator`, `history_mode`.
- With `history_mode: "paginated"` (what both `app-server` and `exec` wrote), each finished item is one `event_msg` line with
  payload type `item_completed`. Its `item.id` is the ID of the live `item/completed` event.
- Item types seen: `UserMessage`, `AgentMessage`, `CommandExecution`, `FileChange`, `DynamicToolCall`. Fields are snake case on
  disk and camel case on the wire (`parsed_cmd` / `commandActions`, `aggregated_output` / `aggregatedOutput`).
- **A tool call and its result are one line**, written when the call ends. A running call, and an approval that waits, are only on
  the wire.
- A user's stop is `event_msg` / `turn_aborted` with `reason: "interrupted"`.
- `response_item`, `world_state` and `token_usage_record` repeat the turn as the model sees it, or hold bookkeeping.
- `parsed_cmd` says what a shell command does: `read`, `search`, a file listing, or `unknown`. It's best effort: `wc -l` is
  `unknown`, and it was empty for a command the sandbox denied.
- **A fork's file doesn't copy the conversation.** Its `session_meta` has `forked_from_id` and `history_base` (`thread_id`,
  `end_byte_offset`): the parent's file up to that byte comes first.

Not checked: files without paginated history, compaction, reasoning, MCP and subagent items on disk, and what
`thread/revert` does to the file.

## app-server

JSON-RPC, one message per line over stdio. The CLI marks it experimental.

- `initialize`, `thread/start` (Codex picks the thread ID), `turn/start`, `turn/steer`, `turn/interrupt`, `thread/resume` and
  `thread/fork` all worked. `turn/interrupt` ends the turn with status `interrupted`.
- Approvals are requests to the client (`item/commandExecution/requestApproval`), with a reason, the command and
  `availableDecisions`. Answered `{"decision": "accept"}`.
- The client can serve its own tools: `dynamicTools` in `thread/start`, called through `item/tool/call`. No MCP server. Needs
  `capabilities.experimentalApi` in `initialize`. They still worked after a resume in a new process.
- Permissions are two settings: `approvalPolicy` and `sandbox`. Model and effort can change per turn.
- `model/list`, `thread/tokenUsage/updated` (with the context window) and `account/rateLimits/updated` cover models and usage.
