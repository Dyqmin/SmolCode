# Codex facts

Verified facts about the `codex` CLI (ADR 0213). Like [cli-facts](cli-facts.md): each fact names the
version it was checked against.

- **Verified against:** codex-cli **0.180.0**, macOS 27.2.1, 2026-12-26, ChatGPT login.
- **Method:** small real turns in a scratch repo (`codex app-server`, one through `codex exec`), and the types from
  `codex app-server generate-ts --experimental`. The probe threads were deleted.

## Transcript files

- `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<local time>-<thread id>.jsonl` (default `~/.codex`). Written by Codex only.
- A line is `{"timestamp", "type", "payload"}`. `session_meta` comes first: `id`, `cwd`, `cli_version`, `source`,
  `originator`, `history_mode`.
- With `history_mode: "paginated"` (what both `app-server` and `exec` wrote), each finished item is one `event_msg` line with
  payload type `item_completed`. Its `item.id` is the ID of the live `item/completed` event.
- Item types seen: `UserMessage`, `AgentMessage`, `Reasoning`, `CommandExecution`, `FileChange`, `DynamicToolCall`, `McpToolCall`,
  `SubAgentActivity`, `ContextCompaction`. Fields are snake case on
  disk and camel case on the wire (`parsed_cmd` / `commandActions`, `aggregated_output` / `aggregatedOutput`).
- **A tool call and its result are one line**, written when the call ends. A running call, and an approval that waits, are only on
  the wire.
- A user's stop is `event_msg` / `turn_aborted` with `reason: "interrupted"`.
- `status` of a command: `completed`, `failed` (exit code -1 when it was stopped) or `declined`.
- `response_item`, `world_state` and `token_usage_record` repeat the turn as the model sees it, or hold bookkeeping.
- `parsed_cmd` says what a shell command does: `read`, `search`, a file listing, or `unknown`. It's best effort: `wc -l` is
  `unknown`, and it was empty for a command the sandbox denied.
- **A fork's file doesn't copy the conversation.** Its `session_meta` has `forked_from_id` and `history_base` (`thread_id`,
  `end_byte_offset`): another file up to that byte comes first. **`history_base.thread_id` is that file's own ID**, the last one in
  its name, not always a thread's: after a revert, a fork points at the file the revert made. Files can point on in a chain.
- **Codex keeps a thread's file open as long as it has the thread**, so FSEvents reports the file's creation and then nothing until Codex
  lets go of it (it reports a write when the file is closed). `~/.codex/thread-writer-locks/<thread id>.lock` exists that long.
  - The process that has a thread keeps that lock file open: `proc_listpidspath` names it, without touching the lock. After a `kill -9` the file stays and nobody has it
    open. A turn's `task_started` then never gets its end, also once another process has resumed the thread (2026-12-27).
  - **Resuming after a crash makes a new lock file** (new inode and creation time), also in a process that started before the turn. A second Codex that is refused
    the thread ("already has an active writer") leaves the file as it is. One lock file means one process (0.180.0, mock model, 2026-12-27).
- **A turn's start and end:** `task_started`, then `task_complete` (also after an error from the model) or `turn_aborted` (a stop, a quit or SIGTERM mid-turn, `replaced` by
  another turn). Compaction and a user's shell command are turns too. Without a network Codex keeps trying and the turn stays open.
  - A review starts with its `EnteredReviewMode` item, not `task_started`. Its reviewer's `task_started` follows and never gets an end; the review's own end is last, also when it's stopped.
  - A goal's next `task_started` comes within 10 ms of the last end. A command that outlives its turn writes its `item_completed` after the end.
  - `thread_settings_applied` is no sign of a resume: ordinary turns write it too, before, in and after them.
  - A client that unsubscribes mid-turn doesn't stop the turn or free the thread.
- The file is there about 0.7 s before its first prompt.
- **Names** (`thread/name/set`, `threadId` and `name`) are in `~/.codex/session_index.jsonl`, not in the rollout: a line `{"id", "thread_name", "updated_at"}` each
  time, the last one counts. Deleting a thread removes its lines.
- **`thread/revert` moves the thread to a new file**, `rollout-<time>-<thread id>_<another id>.jsonl`, whose `history_base` names the
  first file: the old file up to that byte comes first. The old files stay. `thread/delete` removes them all, but refuses while a fork
  still points at one.
  - `beforeTurnId` and every later turn go. `history_base` names the file that has the last turn kept, so a second revert, or one of a turn a fork
    inherited, may point past the file before it. Before the first turn it's null.
  - The answer has the new path. The file is there at once, with settings lines and no prompt. The name and the App tools stay.
  - It works right after `thread/resume` in a new process. An unknown turn, or one already gone: "turn not found". While another process has the
    thread, the resume fails ("already has an active writer").
  - **On a running turn it doesn't fail: it interrupts the turn** and takes it away.
  - Forks made from a removed turn, with and without `lastTurnId`, still had it and went on.
- **Compaction** stays in the file: a `compacted` line, then a `ContextCompaction` item with only an ID.
- **What fills the context** (0.180.0, live and in the file): after each model call an `event_msg` / `token_count` with `info`
  (null when there's nothing to say): `last_token_usage`, `total_token_usage` and `model_context_window`.
  - `last_token_usage.total_tokens` is what fills it now: the last call's input (the cached part included) and output. `total_token_usage` adds up every
    call of the thread, 269k in one that held 25k.
  - `model_context_window` is 95% of the model's `context_window` in `models_cache.json` (`effective_context_window_percent`): 475,000 of
    500,000, 258,400 of 272,000. It changes with the first reply of another model.
  - **A compaction writes `compacted`, then a count, then its item.** That count's parts are 0 and only `total_tokens` is filled, with Codex's estimate of what's
    left: 14.9k, where the next call had 12.5k. In a small thread it can be more than before: 18.7k, then 21.4k, then 18.0k with the next call.
  - Codex compacted by itself between 244k and 246k of 258.4k (a local mock model), which fits 90% of the 272k.
  - A fork, a revert and a resume write no count, and a review writes none in the Session's file.
  - Nothing in the generated types breaks it down, as Claude Code's `/context` does.
- **Reasoning** items were always empty (`summary_text: []`), and nothing streamed, also with `summary: "detailed"` (three models).
- **A subagent has a file of its own.** Its first `session_meta` has `source: {"subagent": {"thread_spawn": …}}`,
  `thread_source: "subagent"` and `parent_thread_id`. A second `session_meta`, the parent's, follows, so only the first one counts.
  In the parent's file it's one `SubAgentActivity` item (`kind: "started"`, `agent_thread_id`, `agent_path`).
- **Codex's own reviewer has one too** (`source: {"subagent": {"other": "guardian"}}`, `thread_source: "guardian_review"`), one per
  thread that used `auto_review`. Deleting that thread leaves it behind.
- `source` of a thread started through `app-server` is `vscode`, whatever the client; `originator` is the client's name.
- **Compression to `.jsonl.zst` exists, but is off.** The feature `local_thread_store_compression` is "under development" and false.
  Switched on in a scratch `CODEX_HOME`, `app-server` replaced a rollout from October with `<same name>.zst` within 20 s of its
  start, with the same modification date. Left off, it didn't touch the file. The app can't read those.

Not checked: files without paginated history, and a subagent's `CollabAgentToolCall` items.

- **Git:** only `session_meta` has it (`git`: `branch`, `commit_hash`, `repository_url`), from the thread's start. `turn_context` has none, so a branch
  made later isn't in the file, and no line links a pull request.
- **`turn_context`** comes once per turn: `model`, `effort`, `approval_policy`, `approvals_reviewer`, `sandbox_policy`.
- **Images** in a `UserMessage`: `{"type": "image", "image_url": "data:…"}` holds the bytes, `{"type": "local_image", "path"}` only the path.

`~/.codex/models_cache.json` is Codex's copy of its model list: `models` with `slug`, `display_name`, `description`, `visibility` (`list`,
`hide`), `default_reasoning_level` and `supported_reasoning_levels` (`effort`, `description`).

## app-server

JSON-RPC, one message per line over stdio. The CLI marks it experimental.

- `initialize`, `thread/start` (Codex picks the thread ID), `turn/start`, `turn/steer`, `turn/interrupt`, `thread/resume` and
  `thread/fork` all worked.
- **`turn/interrupt` ends the turn (status `interrupted`), not its commands.** A `sleep` ran on until
  `thread/backgroundTerminals/terminate` with the `processId` from its `item/started`. Each command leads its own process group, so
  killing Codex's group misses it; closing stdin ends Codex and its commands.
- **Subagents are the same, one level down.** Interrupting the parent leaves the subagent's turn running; `turn/interrupt` with its
  thread ends that turn, not its command; `terminate` needs the subagent's thread ID too. Deleting the parent deletes its threads.
- **A command can outlive a turn that ended normally.** Its `item/completed`, with that turn's ID, and its line in the file come when
  it ends, after `turn/completed`. Until then the file doesn't have the command at all. `item/commandExecution/outputDelta` goes on too
  (0.180.0).
  - `terminate` answers `{"terminated": true}`, then the item comes as `failed`, with exit code -1 or 137 (a shell loop, both seen); for one that's over already it's `false`.
  - **The model is told little,** and no turn starts. Its next request has a developer message, `<command_sessions>running 79319 | exited; poll to collect
    23025</command_sessions>`: numbers, without the command or how it ended. One stopped with `terminate` just isn't in it any more (mock model, 2026-12-27).
  - `thread/backgroundTerminals/list` has `itemId`, `processId`, `command` and `cwd` of the thread's own, not of its subagents'; the PID, CPU and memory were null.
- **`turn/steer`** answered at once while a command ran: Codex took the message without waiting for the command. The file has a second
  `UserMessage` in the same turn; `clientUserMessageId` comes back as `client_id`. After the turn: "no active turn to steer".
- Send `approvalsReviewer: "user"` always: the types say eligible sessions default to `auto_review`, where no approval would
  reach the client.
- Approvals are requests to the client (`item/commandExecution/requestApproval`), with a reason, the command and
  `availableDecisions`. `accept` runs it. `decline` refuses it and the turn goes on, also when it isn't in `availableDecisions`
  (they listed `accept`, an amendment and `cancel`); `cancel` would end the turn too (types).
- A file change's approval may carry `grantRoot` (types, 0.180.0, "unstable"): Codex also asks to write anywhere under that folder for the rest of
  the session. Whether Codex honors it is unclear by its own comment; not seen live.
- A file change's approval has no diff: it's in the `item/started` with the same `itemId`. `accept`, `decline` and
  `acceptForSession` all worked (the next edit of the same file didn't ask); a declined one is on disk as `declined`. It asks for a
  patch outside the writable folders, or for any patch in a read-only sandbox. The model often doesn't try such a patch at all.
- **An MCP tool call asks through `mcpServer/elicitation/request`**, not through an approval: `_meta.codex_approval_kind` is
  `mcp_tool_call`, with `tool_name`, `tool_params` and `persist` (`session`, `always`). `{"action": "accept", "content": {}, "_meta": null}` runs it. With `_meta: {"persist": "session"}` the tool's next call
  didn't ask. `decline`: the call fails with "user rejected MCP tool call" and the turn goes on. `{"persist": "always"}` writes
  `approval_mode = "approve"` under `[mcp_servers.<server>.tools.<tool>]` in `config.toml`; a new process didn't ask either (isolated `CODEX_HOME`, mock model).
- **An MCP server's own elicitation** comes through the same request with `_meta: null` (0.180.0). `mode: "form"` has `message` and `requestedSchema`
  (string, integer, boolean, enum and array of enum all arrived, with their defaults and limits); `content` in the answer reached the server
  unchanged. `mode: "url"` has `message`, `url` and `elicitationId`; `accept` with `content: null` worked. How long Codex waits wasn't tried.
- **The model's questions come in two ways** (0.180.0):
  - The GPT-6 models tried (`gpt-6-luna`, `gpt-6.3-astra`) use `request_user_input_async`, also in Plan mode. No request: an `agentMessage` with `delivery: "async"`,
    `questions` (`title`, `options` as plain strings) and the same as text. The file has it as an `AgentMessage` with the same two fields.
    The tool returns at once. Luna ended its turn; Astra kept it open with `clock.sleep` (120 s), and a `turn/steer` with the answer woke it.
    `gpt-6.2-sol` (low effort) once waited the same way for a nested Session's report (2026-12-27): it slept 60 s at a time and never
    ended its turn, though `start_session`'s result said not to poll, and the report goes only to an idle parent. Since the result says to
    end the turn, as the desktop app's does, the same prompt ended it in 5 of 5 runs and the report came.
  - `gpt-5.6-luna` in Plan mode (`collaborationMode` in `turn/start`) sent `item/tool/requestUserInput`: `questions` with `id`, `header`, `question`, `isOther`,
    `isSecret`, `options`. The answer is `{"answers": {"<id>": {"answers": ["…"]}}}`; the strings reach the model as they are, and a
    question may be left out. In the default mode it had no such tool, also with `default_mode_request_user_input` on.
- **`item/permissions/requestApproval`** came only with the feature `request_permissions_tool` on (off by default, "under development"; Codex then
  sends a `warning`). It has `reason` and `permissions` (`network.enabled`, `fileSystem.write` and the same as `entries`). Granting is sending
  `permissions` back with `scope` `turn` or `session`; `{}` denies it, and the turn goes on. With `session`, a later turn's command wrote there without asking.
- **Requests never seen,** by their types: `account/chatgptAuthTokens/refresh` goes with the `chatgptAuthTokens` login, `attestation/generate` with the capability
  `requestAttestation`, the `openai/form` elicitation with a capability too. `applyPatchApproval` and `execCommandApproval` weren't looked into further.
- **Skills, compacting and reviews** (0.180.0). Nothing lists the TUI's `/` commands, and one sent as text is only text: `/compact` got a reply and
  compacted nothing.
  - `skills/list` (`cwds`) gives `name`, `description`, `interface`, `path`, `scope` (`user`, `repo`, `system`, `admin`), `enabled` and `pluginId`; it answered in
    under 50 ms. `skills/changed` (no fields) comes when a skill's file changes, and once at a thread's start. It has skills of plugins
    (`<plugin>:<name>`) that aren't in the folders below.
  - Codex finds them in `~/.agents/skills`, `~/.codex/skills` (its own in `.system`), and the repo's `.agents/skills` and `.codex/skills`, also in folders inside
    those. The name is the front matter's, else the folder's. Two of the same name are both listed.
  - `$name` anywhere in a message puts the skill's text in the conversation at once; so does an input item `{"type": "skill", "name", "path"}`, and both together
    do it once. With `/name` the model has to look for the file first. In a steered message the model read the file itself, then followed it.
  - `thread/compact/start` answers `{}` and runs as a turn with one `contextCompaction` item.
  - `review/start` (`uncommittedChanges`, `baseBranch`, `commit`, `custom` with `instructions`) runs as a turn too. **Its answer and `turn/completed` have one turn ID,
    `turn/started` another, the reviewer's.** `turn/interrupt` takes only the reviewer's; with the other it's an error.
  - **The names aren't checked,** only that they aren't empty. For a base Codex works out the merge base itself and gives the reviewer its `git diff`: a branch,
    `origin/main`, a tag and `main~0` all worked. An unknown one still starts the turn, and the reviewer is told to look for it. A commit goes to the reviewer as it was
    written (mock model, 0.180.0).
  - A review's result is the last `agentMessage`, with the findings as text; `ExitedReviewMode` has them as data (`review_output.findings`).
  - In the file, the reviewer's lines are among the Session's with a `thread_id` and `turn_id` of their own, its prompt included, and that turn gets no
    end. The reviewer also has a rollout of its own (`source: {"subagent": "review"}`), which stays when the Session is deleted.
  - **The reviewer can't ask:** its `turn_context` has `approval_policy: "never"` whatever the thread's is, and an escalated command fails with "you cannot ask for
    escalated permissions" (mock model, 2026-12-27).
  - `thread/fork` after a review works; `thread/revert` to before one fails ("does not have a persisted start boundary").
  - **Started during a turn, both stop that turn.** A steer with the old turn's ID is then refused.
- **Goals** (0.180.0, 2026-12-27; mock model unless said). `thread/goal/set` (`objective`, `status`, `tokenBudget`, `origin: "user"`) starts a turn at once, and each
  turn that ends starts the next in the same moment, until the goal isn't `active`. An ephemeral thread has no goals.
  - Setting `paused`, or `thread/goal/clear`, lets the running turn finish. `active` starts the next one at once. In 4 of 40 tries a turn had just started when the
    pause arrived; none started after it.
  - **`turn/interrupt` leaves the goal active.** Nothing starts then, but after the reply to the next message the goal goes on.
  - **`thread/resume` with an active goal starts a turn at once,** also after an interrupt. `thread/goal/get` and `/set` work before resuming, so it can be paused first.
  - A steer or a `turn/start` during a goal turn joins it. While the goal isn't active, a message is an ordinary turn.
  - A new `objective` reaches the running turn; its usage goes on. On a `complete` goal it starts nothing. Clearing first resets the usage.
  - `tokenBudget` reached: `budgetLimited`, the turn is told to wrap up, no other starts; `active` with the same budget stays limited. `tokensUsed` leaves out cached input.
  - A usage limit gives `usageLimited`, another error `blocked`. The model's `update_goal` sets `complete`, `blocked` (told to only after three turns with the same
    blocker) or, asked to, `paused`; `create_goal` is only for when the user asks.
  - `thread/revert` to before a goal's first turn works, and leaves the goal as it was. The `thread_goal_updated` line stays, as it comes before that turn, and so does what
    the model was told of the old goal (mock model, 2026-12-27).
  - **Right after the answer to `thread/resume` comes a `thread/goal/updated`** with how the thread's goal stands, also `paused` (3 of 3, 2026-12-27).
  - The goal tools are deferred: the model finds them in `exec` as `tools.goals__update_goal`; the goal's prompt only says `update_goal`.
  - Goal turns run with the thread's settings: `thread/settings/update` sets model, effort, approvals and sandbox.
  - `thread/fork` leaves the goal behind unless `deferGoalContinuation` is true. `thread/revert` and a compaction keep it as it is.
  - On the wire: `thread/goal/updated` (also with the usage, before a pause, still as `active`) and `thread/goal/cleared`.
  - In the file: `thread_goal_updated` when the user sets, pauses or resumes one in a loaded thread, `task_started` with `turn_trigger: "goal"`, no prompt (real run).
    **Not in the file:** that it's complete, blocked or limited. That's in `~/.codex/goals_1.sqlite` only.
- **`auto_review`** (on-request, workspace-write): no request reached the client, for a patch or an MCP call.
  `item/autoApprovalReview/started` and `…/completed` say what was reviewed (`targetItemId`), the result, risk and reason. Only
  approvals were seen. **`never` with `danger-full-access`** asked for nothing, MCP calls included.
- **`thread/fork`** (ADR 0039) works from another process while the parent's has the thread open, idle or in the middle of a turn; the parent goes on.
  - `lastTurnId` is the last turn kept. It may be one the parent inherited: `history_base` then points at the file that has it. An unknown one, and
    one still running, are errors ("turn not found", "identifies an in-progress turn").
  - Without it, a fork made mid-turn has the unfinished turn too, marked as interrupted: the fork's file starts with a
    `turn_aborted` (`reason: "interrupted"`, the parent's turn ID) before its first `task_started`. Also while an App tool call is open: the fork
    has what was finished before the call, and went on from there.
  - A side chat (ADR 0074) made mid-turn, with the app's reminder, on the default model at low effort: it answered the question and left the
    unfinished task alone (one probe, one try in the app).
  - `attachToSource: true` (hidden from ordinary lists, say the types) fails while another process has the parent open: "already has an active writer".
  - The file is there at once, before the first prompt. `cwd` may be another folder. The parent's `dynamicTools` come along.
- `workspace-write` also allows the temp folders (`/tmp`, `$TMPDIR`) unless they're excluded.
- **`thread/start` writes to Codex's config:** it adds the folder to `~/.codex/config.toml` as `trust_level = "trusted"`, without asking.
- The client can serve its own tools: `dynamicTools` in `thread/start`, called through `item/tool/call`. No MCP server. Needs
  `capabilities.experimentalApi` in `initialize`.
  - An entry is a function, or a `namespace` with a name, a description and functions. A call and its item then carry `namespace`; the call's
    `callId` is the item's ID.
  - A namespace's description may have 1024 characters; with more, `thread/start` fails. A function's took 20,000, a property's 5,000.
  - The file gets the call only when it's answered (one line per item), so an open one is only on the wire.
  - **A thread keeps the tools it started with:** they're in its `session_meta` (`dynamic_tools`). A resume in a new process and a fork had
    them; other `dynamicTools` sent with `thread/resume` (not in its types) were ignored without an error.
  - The answer is `{"contentItems": [{"type": "inputText", "text"}], "success"}`. After `success: false` the turn goes on.
  - No approval is asked. A call was left open for 15 minutes: no timeout, and the late answer was used. Meanwhile the model woke up four times
    (a `reasoning` item each) and went on waiting, so an open call isn't quite free. An interrupt ends it: `item/completed` with
    `failed`, and no `serverRequest/resolved`. An answer sent after that does nothing.
  - A subagent has the tools as well; its call comes with its own `threadId`.
  - `wrap_up` (ADR 0142), with Claude's description, on the default model and `gpt-6-luna` at low effort: called once in each turn that did work, before the
    final message, and not for "What is 2+2?". Luna once repeated the card's question in its text.
  - `get_status` (ADR 0178), with Claude's description: asked whether its PR's CI passes, the default model and `gpt-6-luna` at low effort each called
    it once, without a `url` and without running `gh`, and answered from it (read-only thread, a made-up answer).
  - `hand_off_to_session` (ADR 0211), with Claude's texts, on the default model and `gpt-6-luna` at low effort, one turn each: called when a message during a task
    named unrelated real work, and when asked to move the task. Not for a quick question, and not for "I need it first": the default model then
    paused the task and did the new one in place. Luna dropped its task after answering the quick question.
- **`ephemeral: true`** in `thread/start`: the thread has no path, so there's nothing to delete. Good for probes.
- Permissions are two settings: `approvalPolicy` and `sandbox`. Model and effort can change per turn.
- **Images** in `turn/start`'s `input`: `{"type": "image", "url": "data:image/png;base64,…"}` or `{"type": "localImage", "path"}`. Both worked.
- **Settings per turn:** `model`, `effort`, `approvalPolicy`, `approvalsReviewer` and `sandboxPolicy` in `turn/start` hold for that turn and
  the ones after it. `turn/settings/update` (types only) changes a running turn's model, effort and reviewer, not its approval policy or sandbox.
- **Plan mode** (0.180.0, 2026-12-27; seven real turns with `gpt-5.6-luna` and `gpt-6-luna`, the rest on a mock model):
  - `collaborationMode` in `turn/start` or `thread/settings/update`: `{"mode": "plan" | "default", "settings": {"model", "reasoning_effort", "developer_instructions"}}`.
    `model` is required, and it and the effort win over the turn's own `model` and `effort`. `developer_instructions: null` takes the mode's built-in ones.
  - **It stays with the thread** until a turn says `default`: in later turns, after a resume, and after a revert to before the first plan. `thread/resume` answers with
    `collaborationMode`; `thread/start` and `thread/fork` don't. A fork starts in the default mode, with its parent's sandbox.
  - A running turn can't change: `turn/settings/update` refuses the field, a `turn/steer` joins the turn as it is, and `thread/settings/update` holds from the next one.
  - **It's instructions, no lock.** Sandbox and approvals stay as set: with `workspace-write` a command wrote a file unasked. Asked to write one, `gpt-5.6-luna` refused
    ("I'm in Plan Mode"). With `sandboxPolicy: {"type": "readOnly"}` writing fails, and running it anyway asks for approval. Reading and searching worked.
  - **The plan is an item.** The model writes it between `<proposed_plan>` tags, which Codex takes out of the message: `item/started` (type `plan`), `item/plan/delta`,
    `item/completed` with `text` (Markdown), and a `Plan` item in the file. Other text of the message is an `agentMessage` around it.
  - **Nothing waits for approval.** The turn ends as `completed`. Codex's own TUI goes on with the message "Implement the plan." in the default mode; both models then did.
    A message in plan mode instead ("also add …") gave a whole new plan.
  - `gpt-5.6-luna` asked with a request that blocks (`isBlocking: true`, `autoResolutionMs: null`). `gpt-6-luna` asked in a message and proposed a plan in the same turn.
  - **A goal starts no turn in plan mode:** `thread/goal/set` answers `active` and nothing happens. After `default` it needs another `thread/goal/set`.
- `model/list` (paged by `nextCursor`): `model`, `displayName`, `isDefault`, `supportedReasoningEfforts`, `defaultReasoningEffort`,
  `inputModalities`. Efforts differ by model, up to `ultra` and `persistent`. `isDefault` isn't what a thread gets when the config names a model:
  `config/read` has that (`model`, `model_reasoning_effort`).
- `thread/tokenUsage/updated` has the same numbers as the file's `token_count` ("Transcript files"), and comes once more, with the last count, after a resume and at a
  fork's first turn. `account/rateLimits/updated` has the plan's limits ("Plan limits").
- **Accounts** (2026-12-27, 0.180.0, isolated folders with fake logins). The login belongs to `CODEX_HOME` (`auth.json`; `cli_auth_credentials_store` can move it to the
  Keychain, by the folder's real path). So do the config, threads, plugins, model cache and databases; `~/.agents/skills` is read with any folder. The folder must exist.
  - `getAuthStatus {includeToken: false}` works offline: `authMethod` `chatgpt`, `apikey` or null, and `requiresOpenaiAuth`. `account/read` has the email and plan, and failed
    without the network. Under `app-server` a stored login wins over `OPENAI_API_KEY` and `CODEX_API_KEY`; `CODEX_ACCESS_TOKEN` wins over it.
  - `account/login/start {type: "chatgpt"}` gives `loginId` and `authUrl` and listens on port 1455 until `account/login/completed {loginId, success, error}`. A second one, also in
    another process, ends the first. `account/login/cancel` ends it with `success: false`. One that succeeds was seen from the app (2026-12-27), into a second
    folder with the same ChatGPT account.
  - A running process keeps the login it started with, and isn't told when it changes.
  - `session_meta.creator_account_id` says who made a thread, not who pays for its turns: any login in the folder can resume it. A thread of another folder isn't found.
  - A turn without a login (seen for real): 16 s of retries, then a `failed` turn with `codexErrorInfo: {"httpConnectionFailed": {"httpStatusCode": 401}}`. The types also
    have `"unauthorized"`.
  - Codex's own switching between accounts (`accountSession/*`) is off in this version.
- **Plan limits** (2026-12-27, 0.180.0, a Plus plan). `account/rateLimits/read` answers without a thread or a model call, in 0.3 s (a new process: 0.4 s):
  `rateLimits` with `primary` and `secondary` (`usedPercent` 0–100, `windowDurationMins` 300 and 10080, `resetsAt` in seconds), `credits`, `planType`, and beside it
  `accountId`. Any of them can be null.
  - `account/rateLimits/updated` comes after every model call, not in between. It has no account ID. It's documented as sparse: null isn't "none".
  - With the mock: headers for another model's limit gave an update for that `limitId` only; without limit headers one came with every window null.
  - `resetsAt` of the same window moves by a second between updates.
  - A window nobody has used yet: 0, with `resetsAt` a full window from now, moving with the clock. Seen once: both windows went to that before their reset was due.
  - Without a login, or with an API key, the read is an error; updates come with every window null.
  - At the limit (mock only): an update with 100 and `rateLimitReachedType`, `error` with `codexErrorInfo: "usageLimitExceeded"`, a `failed` turn, and a goal
    `usageLimited`. Not seen for real, nor what happens on an account with credits.
  - The file's `token_count.rate_limits` has them in snake case, with the plan but no account; the app doesn't read them.

### MCP servers

Checked with 0.180.0 on 2026-12-27: isolated `CODEX_HOME`s, a mock model and servers of our own, no account.

- **Where they come from:** `[mcp_servers.<name>]` in the user's `config.toml`; the same in a repo's `.codex/config.toml`, only in a trusted folder; plugins. A repo's
  file can also change a user's server (`enabled = false`). A user's server wins over a plugin's of the same name.
- **`config/read {cwd, includeLayers: true}`** takes a few milliseconds and starts no server. `config.mcp_servers` is what counts in the folder; `layers` has each file's own
  part and version, a repo's in an untrusted folder with a `disabledReason`. It has secrets, and it doesn't list plugins' servers.
- **`mcpServerStatus/list` starts servers.** Without a `threadId`: all of them, each time, and never a repo's. With one: failed ones are tried again, and one that isn't
  running yet gets a short-lived copy. `detail: "full"` (the default) starts a second copy of each; so does asking before the thread's servers are up
  (`mcpServer/startupStatus/updated`: `starting`, then `ready` or `failed`).
- `runtimeStatus`: `notStarted` is normal, as Codex remembers the tools and starts the server with the first call. `authStatus` isn't a state: a connected server can be
  `notLoggedIn`.
- **A thread's own `config`** in `thread/start`, `thread/resume` and `thread/fork` merges with the files: `{"mcp_servers": {"a": {"enabled": false}, "b": {"disabled_tools": [...],
  "tools": {"t": {"approval_mode": "approve"}}}}}`; plugins' under `{"plugins": {"<plugin>@<marketplace>": {"mcp_servers": …}}}`.
  - It isn't kept with the thread, and a loaded thread ignores a new one.
  - **A server Codex doesn't know makes the start fail** ("invalid transport in `mcp_servers.x`"), also one from a repo that isn't trusted yet. An unknown plugin does no harm.
  - `disabled_tools` replaces the file's list.
  - With `required = true`, a server that fails makes the start fail.
- **Trust:** `thread/start` with `workspace-write` or `danger-full-access` trusts the folder and loads its servers at once. `thread/fork` and an ephemeral, `read-only` thread don't.
  A new thread without a turn can't be resumed ("no rollout found"), and leaves no file.
- **When a tool asks** (`on-request`, reviewer `user`): without a mode, or `auto`, only tools that aren't marked read-only; `writes` the same, but without offering "always"; `prompt`
  always; `approve` never. With `never` nothing asks. Not seen: `approve` with the reviewer `auto_review`.
- **`config/mcpServer/reload`** takes changed files and sign-ins into loaded threads; a call that runs goes on. It fails when a thread has a `config` for a server that's gone, and the
  thread goes on as it was. So does `mcpServerStatus/list` with that thread: "failed to reload config: invalid transport in `mcp_servers.x`". Turns still work.
- **`config/value/write {keyPath, value, mergeStrategy: "replace", expectedVersion}`** writes only the user's file and keeps the rest of it, but a comment right above a removed entry goes
  with it. `value: null` removes; a `null` inside a value is an error. Errors: `configVersionConflict`, `configValidationError`, `configLayerReadonly`.
  Removing a server that a repo's file only changes breaks every start in that folder.
- **Signing in:** `mcpServer/oauth/login {name, threadId, timeoutSecs}` answers `{authorizationUrl, loginId}` and opens no browser; a repo's server needs the `threadId`. Codex takes the callback on
  a port of its own, so the process has to stay until `mcpServer/oauthLogin/completed {loginId, success, error}`. Another process sees it after a reload.
- `codex mcp logout -- <name>` exits 0 also when there was nothing to remove. `codex mcp add` replaces a server of the same name without asking.
- Sign-ins are kept by `mcp_oauth_credentials_store` (`auto`, `file`, `keyring`). In the Keychain the entry's key has the server's name and address but not `CODEX_HOME` (read in the source at
  `rust-v0.180.0`, not tried), so two homes share it.

From another app's Codex adapter, handled in `CodexRunner`, most of it not seen here: `turn/started` and `turn/completed` can come before
the answer to `turn/start`; an interrupt for a turn that is over gets no answer; subagents run on their own `threadId` over the
same connection and go on after an interrupt; `error` with `willRetry` isn't the end of the turn; steering a turn that just ended
fails with "no active turn" or "expected active turn"; a thread has one writer ("already has an active writer").
