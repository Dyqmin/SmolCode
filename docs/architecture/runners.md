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
    var state: AsyncStream<RunnerState> { get }  // idle, running, awaitingApproval, exited
    func start(sessionID: String?, cwd: URL) async throws
    func send(_ prompt: String) async throws
    func interrupt()                              // stop the current turn (headless: control message; terminal: SIGINT)
    func shutdown()                               // kill the whole process group
}
```

`@MainActor` was added for Swift 6 strict concurrency: the UI drives Runners, and the terminal Strategy
owns an AppKit view. `StrategyCapabilities` and `RunnerState` live in `AppCore` so the UI can depend on them
without importing `Runners`' internals.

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

- Stream events render as **ephemeral in-flight state**, replaced by the persisted JSONL entry when it lands.
  Match by `uuid` (stream `uuid` == JSONL `uuid`, verified) and by `message.id` for `stream_event` deltas
  (`api_message_id`). Never render twice. The JSONL gets an API message's lines only once the whole message
  is done, so an in-flight row can last for a full message (thinking + text + tool call).
- **One control channel (ADR 0028).** Approvals, AskUserQuestion and plan approval arrive as
  `control_request {subtype: "can_use_tool"}` (requires `--permission-prompt-tool stdio`). The app answers
  with a `control_response` (allow with `updatedInput`, or deny with a message). Questions are answered via
  `updatedInput.answers`. All three render as inline cards in the "needs you" flow. Formats are in
  [cli-facts](cli-facts.md).
- The flag is **hidden from `--help`** in 2.1.332 but used by the official Agent SDK. Probe it at startup;
  fall back to a PreToolUse hook if it's ever rejected.
- **Interrupt = the `interrupt` control message.** Never SIGINT a headless process: it exits.
- One process serves several turns while stdin stays open (verified); it exits when stdin closes.
- The `system/init` event tells us which slash commands work headless (see [commands](commands.md)).
- In headless mode, "show terminal" means switching Strategy (stop headless, take the lock, start interactive
  `claude --resume <id>`), with a launching state.
- Per-Session MCP: `--mcp-config <json>` + `--strict-mcp-config` (both verified).

## Session lock

Never let two processes run the same Session.

1. A lockfile per Session in `~/Library/Application Support/AppName/locks/<session-id>.lock`, held with
   `flock` while the Runner is alive. Another app instance can't take it, and the kernel releases it on
   crash.
2. A live-process check: scan `~/.claude/sessions/*.json` for an entry with the same `sessionId` whose `pid`
   is alive and whose start time matches. Both interactive and headless processes register there, so this
   catches `claude` running in a plain terminal or in another tool. (A `sysctl`
   process scan is the fallback if the registry format changes.)

If the Session is locked elsewhere, the UI shows "running in another terminal" and stays view-only (the
live tail keeps working).

## Billing

Only subscription users are supported (ADR 0026). Headless is the default (ADR 0027). The official support
article says `claude -p` still draws from subscription limits; the evidence is in ADR 0023.

- Each Session shows which billing path its turns ran on, read from the transcript's `entrypoint`
  (`sdk-cli` for headless, `cli` for terminal).
- One setting makes the terminal the default for all Sessions, in case Anthropic changes how `-p` is billed.
- Step 0 compares comparable turns on the usage page before we build on headless.
