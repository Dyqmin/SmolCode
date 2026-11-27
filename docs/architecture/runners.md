# Runners

Module: `Runners`. ADRs: [0006](../decisions/0006-pluggable-runner-strategies.md),
[0007](../decisions/0007-embedded-terminal-strategy.md), [0008](../decisions/0008-headless-strategy-stream-json.md),
[0009](../decisions/0009-no-hidden-pty-strategy.md), [0023](../decisions/0023-billing-classification.md),
[0029](../decisions/0029-needs-you-via-permissionrequest-hook.md), [0026](../decisions/0026-subscription-users-only.md),
[0027](../decisions/0027-headless-main-strategy-native-composer.md),
[0028](../decisions/0028-headless-control-channel.md).

## The protocol

```swift
@MainActor
public protocol SessionRunner: AnyObject {
    var capabilities: StrategyCapabilities { get }
    var state: AsyncStream<RunnerState> { get }  // idle, running, awaitingApproval, exited; one consumer (the UI)
    var currentState: RunnerState { get }         // the same, pulled (RunnerPool reads this)
    var lastActivity: ContinuousClock.Instant { get }
    var sessionID: SessionID? { get }
    func start(_ launch: SessionLaunch, cwd: URL) async throws  // .new(id) → --session-id, .resume(id) → --resume
    func send(_ prompt: String) async throws
    func interrupt() async throws                 // stop the current turn (headless: control message; terminal: SIGINT)
    func shutdown() async                         // stop the whole process group, release the Session lock
}
```

`@MainActor` was added for Swift 6 strict concurrency: the UI drives Runners, and the terminal Strategy
owns an AppKit view. `StrategyCapabilities` and `RunnerState` live in `AppCore` so the UI can depend on them
without importing `Runners`' internals.

Changes in step 10/14: `start` takes a `SessionLaunch` instead of an optional ID string, so the caller
(not the Runner) chooses a new Session's ID; `interrupt` and `shutdown` are `async` (writing the control
message, waiting for the exit); `currentState`, `lastActivity` and `sessionID` were added so `RunnerPool` can
apply the policy without consuming `state`, which has one consumer. A Runner is reusable: after its process
ends, `start` may be called again.

**The UI adapts to `capabilities`, never to the concrete type.** No `if runner is EmbeddedTerminalRunner`
anywhere in UI code.

## Strategies

| Strategy | Milestone | Command line | Capabilities |
|---|---|---|---|
| Headless | M1, **default; behind the native composer** | `claude -p --resume <id> --input-format stream-json --output-format stream-json --verbose [--include-partial-messages] --permission-prompt-tool stdio` | `streamingDeltas`, `nativeApprovals`, `nativeComposer` |
| Embedded terminal | M1, second Strategy (TUI-only built-ins, escape hatch) | `claude --resume <id>`, or `claude --session-id <new-uuid>` for a new Session, in a PTY | `embeddedTerminal` |

- **No hidden-PTY Strategy** (driving the TUI with synthetic keystrokes behind a native UI). Rejected as
  fragile.
- The user picks a Strategy per Session. Switching happens **between turns**: both Strategies resume the same
  Session ID, so stop one, take the lock, start the other.
- New Sessions get an ID chosen by the app (`--session-id`), so the JSONL path, Ledger entry and Marker are
  known before the process starts.

## Embedded terminal Strategy (M1, second Strategy)

- `forkpty` via the `Processes` spawn wrapper. `claude` becomes the session leader of its own process group.
  Closing the PTY master sends SIGHUP.
- **The SwiftTerm `TerminalView` is owned by the Runner**, not by SwiftUI. The `NSViewRepresentable` returns
  the existing instance, so scrollback and state survive view recreation. The transcript ↔ terminal toggle
  only changes visibility.
- Scrollback is capped (the default to be set by measurement in M1).
- Terminal output is **never parsed**. The native transcript comes from the JSONL.
- Keys: app shortcuts are ⌘-based. When the terminal has focus, every Ctrl/Esc key goes to the TUI.
- `send(_:)` writes text plus Return into the PTY, only for `terminalFallback` commands and only when the
  Session is idle and the terminal is visible. The composer never types into a hidden terminal (ADR 0009).
- `interrupt()` sends SIGINT to the process group (terminal Strategy only; headless uses the control message,
  ADR 0028). (Esc in the TUI is the user's own path.)
- For a view-only Session, opening the terminal **spawns the process on demand**, with an obvious
  launching state.
- The TUI shows its **folder trust dialog** in folders never trusted interactively (headless skips it). The
  user answers it in the embedded terminal. The app doesn't answer it for them.

### State for terminal Sessions

We don't parse the TUI, so `RunnerState` comes from other signals:

| State | Signal |
|---|---|
| running / idle | JSONL activity (new `assistant`/`user` entries; `system/turn_duration` or `stop_hook_summary` at the end of a turn) and `status` (`busy`/`idle`) in `~/.claude/sessions/<pid>.json` |
| awaitingApproval ("needs you") | ADR 0029: a `PermissionRequest` hook injected per spawn via `--settings` reports at once over a local socket (with the Marker); `PostToolUse` clears it; `Stop` marks the turn done. `Notification` is a slower backup. |
| exited | child exit (waitpid / PTY EOF) |

## Headless Strategy (M1, default)

Code: `HeadlessRunner`, `HeadlessEvent` (stdout), `HeadlessInput` (stdin), `HeadlessCommand`,
`HeadlessLaunching`/`HeadlessConnection` (the process seam), `SupervisedHeadlessLauncher` (spawns through
`ProcessSupervisor`: process group, Marker, Ledger, scrubbed environment).

- **Command:** `claude -p --input-format stream-json --output-format stream-json --verbose
  --include-partial-messages --permission-prompt-tool stdio` plus `--session-id <id>` (new) or
  `--resume <id>`, cwd = the Session's cwd. stdin stays open: one process serves many turns.
- **stdin:** a prompt is `{"type":"user","message":{"role":"user","content":"…"}}`; replies and interrupts
  are control messages (below). One JSON object per line.
- **stdout → `HeadlessEvent`**, decoded leniently (unknown `type`/`subtype` or bad JSON → `.unsupported`):
  `system/init` (`SystemInit`: `slash_commands`, `terminal_slash_commands`, `session_id`, model, cwd,
  `claude_code_version`), `system/status`, `system/permission_denied`, `stream_event` (text, thinking and
  tool-input deltas keyed by `api_message_id`), `assistant`/`user` (with `uuid`, raw `message`),
  `control_request` (`can_use_tool` → `ToolPermissionRequest`), `control_response`, `rate_limit_event`
  (kept raw), `result`. `HeadlessRunner.events` publishes every line in order (one consumer: the in-flight
  rows of step 11); `initInfo` keeps the latest init.
- **`RunnerState` from the stream:** `idle` once spawned; `running` from `send` (or from any turn output
  while idle, e.g. a queued prompt) until `result`; `awaitingApproval` while a `can_use_tool` is pending
  (`pendingRequests`); `idle` after `result` (which also clears pending requests); `exited(status:)` when
  the process ends.
- Stream events render as **ephemeral in-flight state**, replaced by the persisted JSONL entry when it lands.
  Match by `uuid` (stream `uuid` == JSONL `uuid`, verified) and by `message.id` for `stream_event` deltas
  (`api_message_id`). Never render twice. The JSONL gets an API message's lines only once the whole message
  is done, so an in-flight row can last for a full message (thinking + text + tool call).
- **One control channel (ADR 0028).** Approvals, AskUserQuestion and plan approval arrive as
  `control_request {subtype: "can_use_tool"}` (requires `--permission-prompt-tool stdio`). The app answers
  with `respond(to: requestID, with: PermissionDecision)`: `.allow(updatedInput:)` (`.allow(request)` keeps
  the input unchanged), `.deny(message:)`, or `.answer(request, answers:)` for AskUserQuestion (allow with
  `updatedInput.answers`). All three render as inline cards in the "needs you" flow (step 13). Formats are
  in [cli-facts](cli-facts.md).
- **Interrupt = the `interrupt` control message** (`interrupt()`). Never SIGINT a headless process: it
  exits. The CLI acknowledges with a `control_response`, then ends the turn with a `result`.
- **Hidden flag check.** `--permission-prompt-tool` is **hidden from `--help`** in 2.1.332 but used by the
  official Agent SDK. If the process exits before any stdout with `error: unknown option
  '--permission-prompt-tool'`, the Runner reports `HeadlessFailure.permissionPromptToolRejected` in
  `failure` (set before `state` turns `exited`), and `send` throws `RunnerError.notRunning(failure)`. There
  is **no silent fallback**: the PreToolUse-hook fallback of ADR 0028 is not built, and switching to it
  would be a deliberate decision. Other early exits are `unknownOption` or `exitedBeforeOutput`.
- **Shutdown:** close stdin (the CLI exits once stdin closes), wait up to 2 s, then `ProcessSupervisor.stop`
  (SIGTERM → SIGKILL on the group; after a clean exit it only confirms the cleanup), then release the lock.
- **Restart:** `nextLaunch` is `.resume(id)` once a prompt was sent, otherwise the original launch (a new
  Session with no prompt has no JSONL yet, so `--resume` would fail).
- The `system/init` event tells us which slash commands work headless (see [commands](commands.md)).
- In headless mode, "show terminal" means switching Strategy (stop headless, take the lock, start interactive
  `claude --resume <id>`), with a launching state.
- Per-Session MCP: `--mcp-config <json>` + `--strict-mcp-config` (both verified); `HeadlessCommand`
  takes `extraArguments` for these later.
- Tests replay the recorded fixture streams through an in-memory connection and a fake `claude` shell
  script; the real `claude` is never spawned.

## Session lock

Never let two processes run the same Session. Code: `SessionLocking`, `FileSessionLock`,
`LiveSessionRegistry`. `HeadlessRunner.start` takes the lock before spawning and releases it once the
process has exited.

1. A lockfile per Session in `~/Library/Application Support/AppName/locks/<session-id>.lock`, held with
   `flock(LOCK_EX | LOCK_NB)` while the Runner's process lives (`SessionLease`). Another app instance can't
   take it, and the kernel releases it on crash. Session IDs with anything but letters, digits, `-` and `_`
   are refused.
2. A live-process check, read-only: scan `~/.claude/sessions/<pid>.json` for an entry with the same
   `sessionId` whose `pid` is alive and whose start time matches (`procStart`, UTC, whole seconds, against
   the kernel's start time; `startedAt` if `procStart` is missing). Stale files stay behind after a crash,
   so the start time check matters. Both interactive and headless processes register there, so this
   catches `claude` running in a plain terminal or in another tool. The sibling `*.key` files are never
   opened. (A `sysctl` process scan is the fallback if the registry format changes.)

`acquire` returns `SessionLockResult`: `.acquired(SessionLease)` or `.viewOnly(ViewOnlyReason)`
(`.lockedByAnotherInstance` or `.runningElsewhere(LiveSession)`); the Runner turns view-only into
`RunnerError.sessionLocked`. The UI then shows "running in another terminal" and stays view-only (the live
tail keeps working).

## Idle timeout and concurrency limit

Code: `RunnerPolicy` (pure; snapshots and the current time are passed in) and `RunnerPool` (`@MainActor`,
holds the Runners, injected clock). Rules in [process-lifecycle](process-lifecycle.md) and ADR 0011.

- `RunnerPool.sweep()` stops Runners that are `idle` and inactive for `idleTimeout` (default 5 min);
  `runSweeps(every:)` calls it periodically.
- `RunnerPool.start` asks `RunnerPolicy.admit`: below `maxRunning` (default 4) it starts; at the limit it
  first shuts down the least recently used `idle` Runner(s); if every running Session is busy (running a
  turn or awaiting approval) it throws `RunnerPoolError.atCapacity(busy:)` so the UI can ask the user
  (`exceedingLimit: true` starts anyway). A busy Session is never stopped by the policy.

## Billing

Only subscription users are supported (ADR 0026). Headless is the default (ADR 0027). The official support
article says `claude -p` still draws from subscription limits; the evidence is in ADR 0023.

- Each Session shows which billing path its turns ran on, read from the transcript's `entrypoint`
  (`sdk-cli` for headless, `cli` for terminal).
- One setting makes the terminal the default for all Sessions, in case Anthropic changes how `-p` is billed.
- Step 0 compares comparable turns on the usage page before we build on headless.

## In the UI (M1b steps 11–13)

- `SessionRuntime` (AppUI) wraps one `HeadlessRunner`: it consumes `state` and `events`, builds in-flight
  rows from `stream_event` deltas (keyed by `api_message_id`; subagent streams with a `parent_tool_use_id`
  are hidden), and keeps pending `can_use_tool` requests.
- **Nothing renders twice:** an in-flight row is dropped as soon as the transcript outline has an
  `assistantMessage` row with the same `message.id` (the stream's `api_message_id` equals it, cli-facts). The
  prompt just sent shows until a new prompt row appears.
- Process services (`ProcessSupervisor`, `RunnerPool`, `FileSessionLock`) are created on first use. At
  launch the app runs `reapOnLaunch()` then `audit()`; neither spawns anything. `claude` is located on PATH,
  then in `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin` (a GUI app doesn't get the
  login shell's PATH).
- A new Session gets its ID up front (`SessionLaunch.newSession()`); its JSONL path is predicted from the
  cwd encoding, and nothing runs until the first prompt.
- The composer is an `NSTextView`: Return sends, Shift/Option-Return adds a line, Esc interrupts (the
  control message, never SIGINT). A Session whose live process belongs to someone else is view-only.
- Approval, question and plan cards are inline rows after the transcript, never modals. A tool card shows
  what will run (command, file, edit preview), the reason (the text streamed before the request, or Bash's
  description), and Allow Once / Allow for This Session / Always Allow / Deny. "This session" and "always"
  reply with the request's own `permission_suggestions` for that destination (`updatedPermissions`,
  verified for `session`, cli-facts).
