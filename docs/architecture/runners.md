# Runners

Module: `Runners`. ADRs: [0006](../decisions/0006-pluggable-runner-strategies.md),
[0007](../decisions/0007-embedded-terminal-strategy.md), [0008](../decisions/0008-headless-strategy-stream-json.md),
[0009](../decisions/0009-no-hidden-pty-strategy.md), [0023](../decisions/0023-billing-classification.md),
[0029](../decisions/0029-needs-you-via-permissionrequest-hook.md), [0026](../decisions/0026-subscription-users-only.md),
[0027](../decisions/0027-headless-main-strategy-native-composer.md),
[0028](../decisions/0028-headless-control-channel.md), [0030](../decisions/0030-userpromptsubmit-hook-for-terminal-turns.md),
[0164](../decisions/0164-terminal-sessions-read-attention-from-osc-7501.md).

## The protocol

```swift
@MainActor
public protocol SessionRunner: AnyObject {
    var capabilities: StrategyCapabilities { get }
    var state: AsyncStream<RunnerState> { get }  // idle, running, awaitingApproval, exited; one consumer (the UI)
    var currentState: RunnerState { get }         // the same, pulled (RunnerPool reads this)
    var lastActivity: ContinuousClock.Instant { get }
    var sessionID: SessionID? { get }
    func start(_ launch: SessionLaunch, cwd: URL) async throws  // .new(id) → --session-id, .resume(id) → --resume,
                                                  // .fork(id, from:, at:) → --resume <from> --fork-session --session-id <id>
                                                  //   [--resume-session-at <uuid>] (ADR 0039)
                                                  // .rewind(id, at:) → --resume <id> --resume-session-at <uuid>
                                                  //   (Rewind and Edit, `-p` only, ADR 0059)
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


## Harnesses behind the composer

`SessionRuntime` (AppUI) knows a `ChatRunner`: a `SessionRunner` that also reports `RunnerEvent`s (reply text, tool calls, requests,
the turn's end) and takes answers. A reply's ID is the one its lines have in the transcript file, so live rows go when they land. Codex makes each tool
call a reply of its own: calls in a row are drawn as one live row (`InFlightMessage.isOnlySteps`), as they're grouped once written.

- `HeadlessRunner` (Claude Code): `ClaudeEventAdapter` turns its stream into those events. What only Claude Code has (init, permission
  modes, Remote Control, limits, MCP) comes as `RunnerEvent.claude` and is asked through `SessionRuntime.claude`, nil for others.
- `CodexRunner`: one `codex app-server` per Session, JSON-RPC over stdio ([codex-facts](codex-facts.md)). Codex picks the thread's
  ID, so a new Session runs under an ID of the app's. Mode, model and effort go with every turn (`turnSettings`, `CodexMode`). A stop also ends the turn's commands and subagents, and Codex itself if it doesn't answer in 10 s. Every request
  gets an answer, in the shape its kind takes (`result(_:_:)`); one without a card is refused, and the user is told.
  An MCP tool call asks through an elicitation and gets the approval card (`mcpCall`). A server's own form or link gets the form card (`MCPForm`,
  ADR 0224). More access gets the approval card with a line for each thing asked; what isn't known is shown as it came. It comes only with a
  Codex feature the app doesn't turn on. A file edit that also asks for a folder (`grantRoot`) gets such a line too, above the edit. A blocking question gets the question card; it comes only in plan mode.
  The current models ask in a message instead and don't wait for a result: that's `RunnerEvent.question`, not a request.
  App tools (ADR 0142): `AppToolRegistry.codexTools` goes with `thread/start` only, as Codex keeps a thread's tools for good; `callAppTool`
  answers `item/tool/call` from the registry of this start (`AppModel.appTools(for:)`, the same as Claude's), and refuses a subagent's call or one to a tool that is off now.
- `CodexApprovals`, `CodexCommands` and `CodexGoal` hold what `CodexRunner` knows of each, without a process (ADR 0232): a new kind of request goes in
  `CodexApprovals.read`, with its answer in `result`.
- `CodexRPC` is the wire both `CodexRunner` and `CodexHelper` use. The helper is an `app-server` without a thread, for what is asked outside a
  Session (plan usage, signing in, MCP servers); whoever starts one stops it. Codex always runs with `CODEX_HOME` set to the folder the app
  reads (`SupervisedCodexLauncher.home`).
- `HarnessDriver.accountKey(of:)` is the login a Session runs under (`AccountKey`: harness and Account). What the app keeps per login is kept
  under it, so two harnesses never share a value.
- `RuntimeCoordinator.stopIfIdle`: for a change a process reads only at its start. It never ends a turn, a goal, or commands left running.

`HarnessRegistry` (AppUI/Harnesses, ADR 0223) knows the harnesses: their drivers, which one runs a Session (set when it's made here, else read from
the index once), which are set up on this Mac, whose transcript a file is, and watching all their files. A new harness is registered there ([adding a harness](adding-a-harness.md)). Shared code
in AppUI never names a harness; `HarnessLeakTests` fails otherwise, and counts what's left of Claude Code's own features outside its driver.
What a harness has that another may not and has to do something for is an optional part of its driver
(`HarnessParts`, ADR 0232): `contextReport`, `remoteControl`, `terminal`, `fileRestore`, `planMode`, and `connectors`. Being there makes it available. How it only differs is in
`HarnessFeatures`: a mode change during a turn, the cache timer, knowing of other processes. Shared code asks for the part or
`AppModel.has(_:_:)`, never which harness it is. To give a harness one of these: implement the part's protocol, return it from the driver, and offer its
command; `HarnessContractTests` checks that both are there. `StrategyCapabilities` are what a Runner can do; these are known without one.

Codex Sessions are in the index and the sidebar; a new Session picks its harness before its first prompt, in the model menu (`ModelMenu`).
Both have the same composer (ADR 0214); each harness's modes, models, efforts and picks are in its driver
(`ClaudeDriver`, `CodexDriver`), with what a fork, a side chat or a nested Session takes over; `SessionControls` and `ModelMenu` show either.
A driver reads the app through `HarnessContext`, changes nothing in it, and tells it things as a `HarnessEvent` (`AppModel.handle`).
Prompts sent while a Session starts wait for the same start and go out in the order they were sent (`PromptCoordinator`, `lines`); each has its row
until then. A goal is read again once its process runs, as it can have been edited meanwhile.

Sending and starting are the same for both: `PromptCoordinator.send`, and `RuntimeCoordinator.start`, the one way to start a Session's process. It settles the
draft, asks the driver for the Runner and the launch (`prepareStart`), and lets it listen (`connect`) and finish (`started`, `turnEnded`).
`started` returns what the app must act on before the prompt goes out: the harness's new ID for the Session and the file it goes on in. The driver
keeps them (`remember`) only once the index has the ID. If that can't be written, the process is stopped and forgotten, and the next start is a new one.
A Codex process that ends before its thread's first turn takes the thread with it, as Codex can't resume that (codex-facts): `CodexRunner` lets go of
the ID, the next start makes a new thread, and the index and the driver name that one instead. A fork has its file at once, so it's resumed.
There's one start at a time per Session: whoever asks meanwhile waits for the same one, so nobody sends before that's done (ADR 0232). The terminal
starts through the same `SessionLifecycle` (ADR 0233; "Strategy switching" below).
`HarnessContractTests` checks what shared code relies on, for every harness.
A prompt that couldn't be sent goes back to the composer of its Session (`ComposerStore.giveBack`), in front of what's typed; if another Session is
shown by then, once its own is selected.
A question without a result to wait for (`SessionRuntime.question`) shows the same card as one that blocks. It outlives its turn and the process: the
answer is an ordinary message (`PromptCoordinator.respond`), into the running turn or as the next prompt. Answering, Skip, any other message or a stop closes it. Until
then the Session needs the user. After a restart it's only the text in the transcript.
**A proposed plan** (ADR 0072) is a `ProposedPlan`, from a request that waits (`ExitPlanMode`) or from a turn that ended with one
(`RunnerEvent.planProposed`, `SessionRuntime.plan`). `SessionRuntime.waiting` is what the card above the composer shows: a request, a question, else the plan. A plan
without a request stays as a question does. After a restart it's found in the transcript when the Session is opened, and again whenever that changes
(`PlanCoordinator.transcriptChanged`, `HarnessPlanMode.waitingPlan`, `CodexTurns.waitingPlan`); the runtime takes it over at the first start (`handOver`). `PlanCoordinator.answer` has the driver carry the answer out
(`HarnessPlanMode.answer`): Claude Code's decides on the request, with the mode to go on in, Codex's returns the next message, "Implement the plan." or the comments. If that can't go out, the plan
is there again.
**Plan mode in Codex:** `CodexPicks.plans`, beside the mode the plan will be carried out in, never a last pick. `CodexRunner.turnFields` names the mode (`collaborationMode`) in turns
that plan, and once more to leave it: the thread keeps it, and `thread/resume` says so. The app's word counts: a thread left in plan mode by the TUI goes on in the default one
here. A planning turn is read-only and asks for more (`CodexMode.planPolicy`). A message for the other mode doesn't join a running turn but waits for the next (`sendNow`). A
goal is refused, as Codex would start nothing.
A Codex fork (ADR 0039) launches as `.fork` with Codex's own IDs, the parent's thread and the last turn to keep: `thread/fork`. `CodexDriver.forkPoint`
picks the turn from `CodexTurns` when the fork is made (`PendingFork.point`).
A side chat (ADR 0074) is the same launch without a last turn, so it can be asked in the middle of one; `RuntimeCoordinator.start` starts either harness's.
A rewind (ADR 0059) launches as `.rewind` with the first turn to take away: `thread/resume`, then `thread/revert`, whose answer names the new file.
`CodexDriver.rewindPoint` finds the turn, and refuses a message that didn't begin one (`CodexTurns.turn(begunBy:)`).
Commands ([commands](commands.md), "Codex"): `CodexRunner.perform` starts a compaction or a review as a turn. It takes no messages, so one sent meanwhile waits
and starts the next turn. A review is stopped by its reviewer's turn (`reviewerTurn`). In the transcript it's a prompt, `/review …`; what the
reviewer was told is left out (`CodexDecoder.threads`), and its steps belong to the review's turn (`CodexTurns`). A rewind to before one is refused.

**Commands that outlive their turn** (ADR 0225). `CodexCommands` follows every command from its start, subagents' too, with the turn it was started in. When
its thread's turn ends it's `outlived`: `RunnerEvent.runningCommands` has all of those, each time that changes, and `commandEnded` says how one ended.
`stopCommand` ends one; the turn's `interrupt` takes only those of its own turn. `SessionRunner.hasRunningCommands` keeps the process (`RunnerPool`). The output isn't an
event: the open list (`RunningCommandsButton`) asks for it once a second (`commandOutput`). What became of them goes with the user's next message
(`CommandNotes`, kept in the app's defaults), except to a nested Session from its parent. While a goal runs, they join its running turn instead
(`GoalCoordinator.tellOfCommands`, ADR 0225), at the command's end or the next turn's start; `ChatRunner.tellRunningTurn` never starts one. Before the app itself stops a process it notes them (`CommandNotesStore.processEnds`).
Rewinding and editing a message stop them; the dialog and the editor say so. A command the app stops, with its turn or on its own, is remembered
(`CommandNotesStore`, by `RunnerEvent.commandStopped`): Codex writes it as failed, and the transcript shows "Stopped" (`TranscriptModel.isStopped`).
Known gap: a crash of the app leaves no notes.

## Strategies

| Strategy | Milestone | Command line | Capabilities |
|---|---|---|---|
| Headless | M1, **default; behind the native composer** | `claude -p --resume <id> --input-format stream-json --output-format stream-json --verbose [--include-partial-messages] --permission-prompt-tool stdio` | `streamingDeltas`, `nativeApprovals`, `nativeComposer`, `remoteControl`, `appTools` |
| Embedded terminal | M1, second Strategy (TUI-only built-ins, escape hatch) | `claude --resume <id>`, or `claude --session-id <new-uuid>` for a new Session, in a PTY | `embeddedTerminal` |

- **No hidden-PTY Strategy** (driving the TUI with synthetic keystrokes behind a native UI). Rejected as
  fragile.
- The user picks a Strategy per Session. Switching happens **between turns**: both Strategies resume the same
  Session ID, so stop one, take the lock, start the other.
- New Sessions get an ID chosen by the app (`--session-id`), so the JSONL path, Ledger entry and Marker are
  known before the process starts.

## Embedded terminal Strategy (M1, second Strategy)

Code: `EmbeddedTerminalRunner`, `TerminalCommand`, `TerminalLaunching`/`TerminalConnection` (the process
seam), `SupervisedTerminalLauncher` (spawns through `ProcessSupervisor` with `SpawnIO.pty`),
`TerminalSurface` + `TerminalContainerView` (hosting), `KeyRouting`, `TerminalBridge` (the view's delegate),
and the state: `ProgramStatusTracker`, `TerminalAttentionCenter`.

- **Command:** `claude --session-id <id>` (new) or `claude --resume <id>`, plus the Session's model, mode
  (`--permission-mode`, the mode the menu shows; `--allow-dangerously-skip-permissions` only in Bypass,
  ADR 0165), effort and MCP flags, nothing injected, in a PTY sized to the terminal view (80×24 until the view has a size), cwd = the Session's cwd.
  Environment: the scrubbed spawn environment plus `TERM=xterm-256color`, `COLORTERM=truecolor`, `LANG`
  if no locale is set; the parent terminal's identity (`TERM_PROGRAM`, `ITERM_*`, …) is removed.
- `forkpty` via the `Processes` spawn wrapper. `claude` becomes the session leader of its own process group.
  Closing the PTY master sends SIGHUP.
- **The SwiftTerm `TerminalView` is owned by the Runner** (`terminalView`, one per Runner, kept across
  restarts), not by SwiftUI. `TerminalSurface(runner:)` (an `NSViewRepresentable`) creates an empty
  `TerminalContainerView` and moves the Runner's view into it; a newer container takes it from an older one,
  and dismantling a container leaves a view it no longer holds alone. So scrollback and state survive view
  recreation. The transcript ↔ terminal toggle only shows or removes the surface; hosting it focuses the
  terminal. `TerminalSurface` shows nothing for a Runner without `.embeddedTerminal`.
- **Scrollback is capped at 2,000 lines** (`EmbeddedTerminalRunner.scrollbackLines`). The JSONL keeps the full
  history; the scrollback is short-term context. At ~120 columns that is a few MB per terminal, so four
  open terminals stay well inside the memory budget (ADR 0012). To be confirmed by the memory tests.
- After the process exits, the view stays (scrollback kept) and gets a reset of the modes a killed TUI may
  leave on (mouse reporting, bracketed paste, alternate screen, hidden cursor).
- Terminal output is **never parsed** by the app. The native transcript comes from the JSONL. The one
  exception is a protocol, not the screen: SwiftTerm parses the TUI's OSC 7501 program status (below).
- **Keys:** app shortcuts are ⌘-based. While the container is in a window, a local key monitor sends every
  key with Ctrl (and no ⌘), and Esc, straight to the focused terminal, before menus, SwiftUI shortcuts and
  the window's key-view loop (Ctrl-Tab) see it. ⌘ keys follow the normal path to the app menu (SwiftTerm
  doesn't claim them). Option types characters (`optionAsMetaKey = false`), as in any Mac text field.
- The terminal's own delegate handles copy/paste with the general pasteboard, opens only `http(s)` links,
  and ignores the bell (calm), titles and the Kitty clipboard protocol.
- `send(_:)` writes text plus Return into the PTY, only for `terminalFallback` commands and only when the
  Session is idle and the terminal is visible (`isTerminalVisible`: in a window, not hidden); otherwise it
  throws `RunnerError.terminalNotVisible` or `.sessionBusy`. The composer never types into a hidden terminal
  (ADR 0009).
- A fallback command that has to open the terminal first is the launch's positional prompt (`start(_:cwd:prompt:)`, through `RunnerPool.start`'s
  `spawn`). It belongs to that launch: one that's refused or fails forgets it, and the next launch doesn't run it.
- `interrupt()` sends SIGINT to the process group (terminal Strategy only; headless uses the control message,
  ADR 0028). (Esc in the TUI is the user's own path.)
- **Shutdown:** close the master (SIGHUP), wait up to 1 s (`hangUpGrace`) for the exit, then
  `ProcessSupervisor.stop` (SIGTERM → SIGKILL on the group; after an exit it only confirms the cleanup), then
  release the lock.
- **Restart:** `nextLaunch` is `.resume(id)` once a turn ran (a `working` or `done` program status), otherwise
  the original launch. `lastActivity` moves on start, typing, output and program status changes.
- For a view-only Session, opening the terminal **spawns the process on demand**, with an obvious
  launching state.
- The TUI shows its **folder trust dialog** in folders never trusted interactively (headless skips it). The
  user answers it in the embedded terminal. The app doesn't answer it for them.

### Plain terminals (ADR 0197)

`ShellTerminal` is the side pane's shell, not a Runner. It shares the pieces above: `TerminalConnection`, `TerminalBridge`,
`TerminalContainerView` with its key routing, a view it owns. What differs: it starts once its view has a size (the first prompt is
written at the right width), takes the theme's font and colors (the 16 ANSI ones too), keeps 5,000 lines, and gets the keyboard only through `focus()`.
`runsProgram` compares the PTY's foreground process group with the shell's.

### State for terminal Sessions

We don't parse the TUI's screen. `RunnerState` and the Attention state come from the **Program Status Protocol
(OSC 7501)** the TUI writes into its PTY (ADR 0164; CLI 2.1.326 or later; [cli-facts](cli-facts.md), "Program
Status Protocol"). SwiftTerm implements it: it answers the TUI's feature query (`ESC ] 7501 ; ?`, without which
the TUI reports nothing), keeps the records, and calls `programStatusChanged` on `TerminalBridge` with every
change (changes may be coalesced). The Runner reads only the **root record** (id `""`); child records
(background tasks, monitors, MCP tasks) are ignored. `ProgramStatusTracker` maps it:

| Root record | Attention state | `RunnerState` |
|---|---|---|
| `working` | working | running |
| `blocked` (`kind` permission, question or auth) | needs you | awaitingApproval |
| `done`, `error` | done, not reviewed | idle |
| `idle`, cleared or none | idle; done, not reviewed stays until reviewed | idle |
| process exit | needs you / working → idle; done, not reviewed stays | exited (waitpid) |

The TUI reports `idle`, not `done`, after a denied prompt or an interrupt, so those turns don't ask for review.
The folder trust dialog reports `blocked`, so it shows as needs you.

- The Session is the PTY's, so no attribution is needed. The records of an earlier process are cleared at
  each start.
- **To the UI:** `TerminalAttentionCenter` (`@MainActor @Observable`, one per app) publishes
  `attention: [SessionID: AttentionState]` (absent = idle). Each `EmbeddedTerminalRunner` feeds it its root
  record (`receive(_:for:)`) and maps the returned state to `RunnerState`; without a center (tests) the Runner
  keeps its own tracker. `markReviewed` turns done, not reviewed into idle.
- An older CLI sends no reports: its terminal Session shows no state. There is no hook fallback, and nothing is
  passed with `--settings`.
- Registry and JSONL activity (step 7) don't count for a Session with a process of this app (read-model.md,
  "Live tail").

## Headless Strategy (M1, default)

Code: `HeadlessRunner`, `HeadlessEvent` (stdout), `HeadlessInput` (stdin), `HeadlessCommand`,
`HeadlessLaunching`/`HeadlessConnection` (the process seam), `SupervisedHeadlessLauncher` (spawns through
`ProcessSupervisor`: process group, Marker, Ledger, scrubbed environment).

- **Command:** `claude -p --input-format stream-json --output-format stream-json --verbose
  --include-partial-messages --permission-prompt-tool stdio` plus `--session-id <id>` (new) or
  `--resume <id>`, cwd = the Session's cwd. stdin stays open: one process serves many turns.
- **stdin:** a prompt is `{"type":"user","message":{"role":"user","content":"…"}}`, or with images a block
  array, the `image` blocks first, then the text (`send(_:images:)`, capability `imageInput`; ADR 0170); replies and interrupts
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
  (`api_message_id`). Never render twice. The JSONL gets one line per content block; 2.1.332 writes all of a
  message's lines together ~10–20 ms after `message_stop` (cli-facts, "Recordings and drift check"), so an
  in-flight row bridges the whole API message. Its text reaches the row at most every 100 ms (`SessionRuntime`
  holds text and thinking deltas back; any other event publishes them first, ADR 0163) and fades in, paced
  (ADR 0138). It still hides each block as its line lands and goes once all
  are written, which also holds if a later CLI writes lines block by block.
- **One control channel (ADR 0028).** Approvals, AskUserQuestion and plan approval arrive as
  `control_request {subtype: "can_use_tool"}` (requires `--permission-prompt-tool stdio`). The app answers
  with `respond(to: requestID, with: PermissionDecision)`: `.allow(updatedInput:)` (`.allow(request)` keeps
  the input unchanged), `.deny(message:)`, or `.answer(request, answers:)` for AskUserQuestion (allow with
  `updatedInput.answers`). All three render as inline cards in the "needs you" flow (step 13). A question card
  shows one question at a time ("1 of 2", Skip, Next, Answer on the last), radio buttons for one answer and
  checkboxes for several, "Other" as a choice with a field, the `header` as a tag and the chosen option's
  `preview` (ADR 0104). Skipped questions are left out of `answers`; answering none allows without answers. Formats are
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
- Connectors (MCP servers; M2 step 31, ADRs 0130, 0135): each Runner has a `launchArguments` provider, asked on
  every start. The app answers with its folder's `MCPSelection` (`mcpFolderSelections`, ADR 0135): `all` adds
  nothing; `none` adds `--mcp-config '{"mcpServers":{}}' --strict-mcp-config` (`strictArguments`); `excluding`
  denies the switched-off servers' tools (below). `MCPDiscovery` reads the config files' servers (user, local,
  project scope, minus rejected ones; read-only). The per-Session `only([names])` with an inline config (ADR 0093)
  is gone; its `session_mcp` table isn't read.
- MCP status, sign-in and every server switchable (ADR 0135): the popover switches make
  `excluding([names])`, which adds one `--disallowedTools=mcp__<server>,…` argument (deny rules; works for plugin
  servers and claude.ai connectors, writes nothing). `mcp_toggle` is never sent (it persists). Status
  (`mcp_status`) and sign-in (`mcp_authenticate`, then `mcp_reconnect` for claude.ai) go through `MCPControlling`:
  the Session's running `HeadlessRunner`, else an `MCPHelperProcess` (a prompt-less `claude -p` stream-json with
  `--no-session-persistence`) started only by a click on Check or Sign In and stopped once nothing waits on it,
  and on quit. The last status is kept per folder and Account (`ConnectorStore.statuses`), and saved (below).
- The popover lists only usable servers (no sign-in there); servers the last status shows `needs-auth`
  or `failed` are added to the deny list at every spawn (`ClaudeConnectors.arguments`), and the status is re-read
  from the running process after turns (`ConnectorStore.turnEnded(at:)`, at most once a minute). Connect lives in the MCP
  Servers sheet (Active / Not active).
- Per-tool permissions (`MCPToolPolicy`, app defaults `mcpToolPolicies`) join the spawn flags through
  `MCPLaunchRules` (one `--disallowedTools=` and one `--allowedTools=` argument). The sheet's ⋯ menu does
  Refresh Tools List (`mcp_reconnect`) and Disconnect (claude.ai: opens claude.ai's connector settings; others:
  `claude mcp logout`).
- Switches and status: `ConnectorStore.selection(at:)` is the folder's state (`mcpFolderSelections`,
  per folder and Account; absent = all), shared by every Session there; `select(_:at:)` restarts the folder's
  idle headless processes. `session_mcp` is no longer read. Statuses are saved (`mcp-status.json`, `MCPStatusArchive`), loaded at
  launch, and their Account-wide part (`accountStatuses`: claude.ai and plugin servers) fills every folder of
  the Account (`MCPStatusSnapshot.coversFolder` false when only that part is known). `processStarted(at:)`
  reads the status from a Session's process after it starts.
- The MCP editor (ADR 0130) changes servers only with `MCPConfigCommand` (`claude mcp add-json / remove /
  logout`, one supervised process per click, in the Session's folder under its Account); the app never writes the
  CLI's config.
- ADR 0229: all of this is Claude Code's part of `HarnessConnectors` (`ClaudeConnectors`), the optional `connectors` of a driver. `ConnectorStore` keeps
  the choices, statuses and sign-ins for every harness, under `storageKey(of:)` the Account: Claude's Account number, else `accountKey`'s text.
  Work takes a `ConnectorPlace` (Session, folder, Account, the harness's part) when it starts, so its result is filed where it was asked for (ADR 0232).
  A process that can be asked is a `ConnectorControl`. `ConnectorTraits` has what differs in the UI: scopes, transports, texts, whether asking is free.
- Codex's part is `CodexConnectors` (AppUI) over `Runners/CodexConnectors.swift`:
  - `CodexConnectorRules.overrides(for:)` turns the choice into the thread's `config`, against a `config/read` made in `CodexRunner.openThread`. Without rules
    nothing is read or sent. A repo's server in a folder that isn't trusted yet is handled there too.
  - `CodexConnectorHelper` answers Refresh and Connect. Connect always takes a helper; the Session's own process then reloads. The status waits until the
    servers have started (`CodexConnectorStartup`), or Codex would start each twice.
  - Opening the popover or the sheet asks nothing, and no status is read after turns. A Session's start reads one only when its folder has none.
  - A running thread doesn't list blocked tools, nor any tool of a server that's off: `complete(_:from:choice:)` keeps them as last seen.
  - `CodexConnectorEditor` adds and removes in the user's `config.toml` (`config/value/write`). `serversChanged` then reloads the running threads of that
    `CODEX_HOME`; one that refuses, or runs with everything off, is stopped if idle (`stopIfIdle`).
  - Refresh does the same with a Session whose Codex can't tell a status any more (`ConnectorControl.needsRestart`), then asks a helper. A busy one, or one with
    running commands, stays, and the message says why.
  - The config's secrets stay in `CodexConnectorConfig`; what leaves it has only the names of variables and headers.
  - `CodexConnectorsProbe` runs all this against a real Codex in a `CODEX_HOME` of its own, without a model call: `SMOLCODE_REAL_CODEX=<codex>`.
- Tests replay the recorded fixture streams through an in-memory connection and a fake `claude` shell
  script; the real `claude` is never spawned.

## Goals (ADR 0226)

`ChatRunner.pursue` works towards an objective as one long turn: the state stays `running`, `.goal(.turn)` tells each of the harness's turns, and at the end come
`.goal(.halted(end))` and one `turnEnded`. `haltGoal` lets the running turn finish; `interrupt` halts the goal too. Nothing but `pursue` starts it again.

- **Codex** (`CodexRunner`, "Goals"; what it decides is in `CodexGoal`): sets the thread's settings, then the goal. A turn that ends with the goal `active` (by `thread/goal/updated`) keeps the state
  `running`; if no other starts within `stopGrace` the goal is paused. `interrupt` pauses first and stops a turn that still starts. Before every `thread/resume` a stored active goal
  is paused. One the agent set because the user asked in words is taken over (`.adopted`). Right after `thread/resume` Codex tells how the goal stood: until ours is
  set (`CodexGoal.wasSet`) that is ignored, or it would end the goal being started, and the next `active` would look like the agent's own.
- **Claude Code** (`HeadlessRunner.passes`): halting sends `/goal clear`. The goal's `result` is held until the clearing's own came, so a message can't set it off in between, and the
  app hears nothing of that turn. A turn that ends without a halt is a met goal; `HarnessDriver.goalWasMet` checks the file for one judged impossible.
- **A goal the last process left active** is cleared the same way before the first message (`clearStoredGoal`), when the transcript's last check didn't find it met: `--resume` brings
  it back.
- Three turns in a row without a tool call end as `.noProgress`.

`GoalsModel` (`AppUI/Goals`) keeps each Session's `SessionGoal` and how goals ended (`GoalOutcome`, by the transcript's length then) in the app's defaults. A goal
stored as running at launch is paused. The clock (`GoalCoordinator.runClock`) runs only in the state `running` and stands still during sleep; at the limit the goal is halted.

## Session lock

Never let two processes run the same Session. Code: `SessionLocking`, `FileSessionLock`,
`LiveSessionRegistry`. `HeadlessRunner.start` takes the lock before spawning and releases it once the
process has exited.

1. A lockfile per Session in `~/Library/Application Support/SmolCode/locks/<session-id>.lock`, held with
   `flock(LOCK_EX | LOCK_NB)` while the Runner's process lives (`SessionLease`). Another app instance can't
   take it, and the kernel releases it on crash. Session IDs with anything but letters, digits, `-` and `_`
   are refused. The lockfile is opened close-on-exec and close-on-fork (`O_CLOFORK`, macOS 27; on 26
   `FD_CLOFORK` right after opening): a `forkpty` child (terminal Strategy) holds a copy of every descriptor
   until it execs, and a flock belongs to the open file, so without it a released lock still looked held for
   that moment and a Session could open view-only.
2. A live-process check, read-only: scan every Account's `sessions/<pid>.json` (ADR 0109) for an entry with the same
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
  `runSweeps(every:)` calls it every 30 s while a Runner has a process: `start` begins it, and it ends when none is
  left, so an app with no process running has no timer (ADR 0173).
- `RunnerPool.start` asks `RunnerPolicy.admit`: below `maxRunning` (default 4) it starts; at the limit it
  first shuts down the least recently used `idle` Runner(s); if every running Session is busy (running a
  turn or awaiting approval) it throws `RunnerPoolError.atCapacity(busy:)` so the UI can ask the user
  (`exceedingLimit: true` starts anyway). A busy Session is never stopped by the policy.
- Stopping one takes seconds, so the pool looks again before each: one that got a prompt meanwhile stays.
- Pinned Runners (`RunnerPool.pinned`, Remote Control on) and those with running commands (ADR 0225) count as busy: never swept or evicted.

## App tools (ADR 0142)

The app serves its own tools to headless processes as SDK MCP servers over the control channel (cli-facts, "MCP
servers hosted by the app"); no process or port of their own.

- `AppToolRegistry` (Runners) holds `AppToolServer`s (`<app>_<group>`, names from `AppToolNames` in AppCore),
  each with `AppTool`s: name, description, input schema, `alwaysLoad`, approval (`automatic` or `ask`), and an
  async handler that returns the result text (it may ask something first, ADR 0178).
  `AppToolRegistry.standard(nextStep:pullRequestStatus:nestedSessions:)` is today's set: `wrap_up` in `<app>_turn`, the Next step
  card (ADRs 0142, 0143), `get_status` in `<app>_pr` (ADR 0178), and `start_session` / `dismiss_task` / `message_session` in `<app>_session` (ADRs 0205, 0206). A handler
  gets the call's arguments and its `tool_use` ID (`AppToolCall`). A server may carry `instructions` (rules for using its
  tools together) and `waitsForTheUser` (a week as its `timeout`). The registry is built per Session
  (`AppModel.appTools(for:)`), since `get_status` answers for it.
- Spawn flags (`ClaudeConnectors.arguments(_:appTools:)`): `--mcp-config` with the servers as `type: sdk` (plus
  `--strict-mcp-config` when the folder's Connectors are all off), and `--allowedTools` rules for the
  `automatic` tools. Terminal spawns get none (the TUI has no control channel).
- `HeadlessRunner.appTools` is asked on every start like `launchArguments`. The Runner answers each
  `mcp_message` control request with `control_response` → `mcp_response` from `AppToolRegistry.respond`
  (always an answer: a JSON-RPC error when it can't), once the tool is done, so answers can come in another
  order than the requests; a call the CLI gives up on (`notifications/cancelled`) or the process leaves behind has its
  handler's task cancelled; it allows a `can_use_tool` for an `automatic` App tool itself, without a card.
- `mcp_status` rows with `source: sdk` are not Connectors (`MCPServerStatus.list` drops them).
- The Settings switch "End turns with a Next step card" (`nextStepTool`, on by default) leaves `wrap_up` out;
  it applies from a Session's next start.
- Tests: `AppToolsTests` (registry, Runner over an in-memory process); `realCLICallsOurWrapUp` and
  `realCLICallsOurGetStatus` each run one real turn with `SMOLCODE_REAL_CLI=<claude>` (`--no-session-persistence`;
  `SMOLCODE_REAL_MODEL` picks another model for the second). The CLI simulator doesn't replay
  `mcp_message` yet.

- **`get_status`** (ADR 0178, the desktop app's `ccd_pr` `get_status`; its rules in cli-facts, "`ccd_pr` in
  detail"): `AppTool.getStatus(_:)` with an optional `url` (one of the Session's PRs), `automatic`, not always loaded. Its answer
  (`AppModel.pullRequestReport`) indexes the transcript's new lines, then refreshes the Session's PRs and branches (`PullRequestsModel.refreshNow`,
  read-model.md "Pull requests"), then returns `PullRequestReport.text`: the desktop app's JSON shape without the
  CI monitor (`bound`, `pr`, `checks`, `reviewDecision`, mergeability, `unresolvedReviewThreads`, `mergeQueue`,
  `otherBoundPrs`; the bound PR is the one `url` names, else the newest open one). Codex has it too (ADR 0178). Not yet: `bind_pr`, `set_monitor`, another Session's PRs.

- **Nested Sessions** (ADR 0205, the desktop app's `ccd_session` `start_session`; its rules in cli-facts, "`ccd_session`
  `start_session` in detail"): `NestedSessionTools` (Runners) has the texts, `NestedSessionsModel` (AppUI, `Nested/`) the records,
  `NestedSessionCoordinator` the behavior.
  - Records (`NestedSessionRecord`: kind, state, options, parent, child, the calls' `tool_use` IDs) and notes the parent's
    Claude hasn't had yet (`NestedNoteRecord`) live in the index database.
  - `startNested` checks for a free slot first, then makes the worktree, sets the folder, Section, Account, name and
    controls, starts the process and sends the brief. No slot: `waiting`, tried again after any turn ends (`settle`).
    Any other failure: the card is open again with the reason.
  - An `offer`'s handler waits on `NestedSessionsModel.answer(to:)`: the card, ⌘↩ / Esc in an empty composer, or
    cancellation answers it.
  - "Don't ask again" (ADR 0205): `NestedOfferPolicy` (`nestedOfferPolicy` in the app's defaults, also in Settings) is read at
    each offer. Anything but `ask` answers the call at once, with no card, and the result says why.
  - Forks (ADR 0211): `hand_off_to_session` (`handOffCall`) and `start_session` with `context: "fork"` set the record's
    `fork`. `startNested` then has `ForkCoordinator` cut the child from its parent, so it launches as `.fork` like the user's own; its brief is
    the task alone (`NestedBrief` with an empty background). A moved task that had to wait for a slot is cut at the call that
    moved it (`HarnessDriver.forkPoint(atCall:in:)`). One that can't start leaves no card: Claude is told to go on with it here.
  - `turnEnded` writes the note; `deliverNotes` continues an idle parent (`canContinue` has the conditions); notes a message takes along are
    taken (`NestedSessionsModel.take`) until it went out, so no other message has them too;
    `addingNotes` puts the rest in front of the user's next message as a system reminder. A `/command` goes alone.
  - `messageSessionCall` stores the follow-up as a note addressed to the child; `deliverMessages` sends an idle child all of
    them as one turn (ADR 0206). `settle` serves children before parents, so a parent isn't continued while a child is.
  - `nestedRequest(of:)` is the child's request the parent's composer shows (`PendingApprovalCard`, `from`); the answer goes to
    the child's own `SessionRuntime`.
  - Codex (ADR 0205): `NestedSessionTools.harness` picks the texts and leaves out `model`. Its forks (ADR 0211) have no last turn while the call is
    open, else the turn that moved the task (`setForkPoint`). A child has its parent's harness;
    `RuntimeCoordinator.start` starts either's process. An open offer is a tail row (`withOpenOffer`), as Codex's file has the call only once
    it's answered. Tests: `CodexNestedSessionsTests` (in-memory `app-server`, `CodexDriver.launcher`).
  - Not given to side chats (`SideChatStore.isSideChat`) or to nested Sessions, also not while one starts (`startingChildren`). The Settings switch is `nestedSessions`.
  - Tests: `NestedSessionsTests` (whole flows on in-memory processes, `ClaudeDriver.launcher`),
    `realCLIUsesTheNestedSessionTools` (real turns, on request).

### Porting a desktop app tool

The desktop app's definition is the spec. Its description, field descriptions and results carry lessons from
real use that we can't predict; our first `wrap_up` was written from scratch and made Claude write its reply
twice, a case the desktop app's text already covered.

1. **Read theirs first:** `scripts/desktop-tool <name>` prints the newest definition (description, schema,
   field descriptions), the most common results (including refusals and the advice they add) and real calls,
   from local desktop transcripts. Read-only; never commit its output.
2. **Carry over every rule** of the description, field descriptions and results: when to call it, ordering
   against other output, limits, what the result tells the model to do next. Wording may be ours; a rule may
   only be dropped when it needs a feature we don't have, and each dropped or changed rule is listed in the
   tool's ADR with why.
3. **Answer like they do:** the result says what the user now sees and what the model should do next, per
   case (shown, not shown, refused), not just "done".
4. **Record** the definition's rules and the CLI version they were read from in `cli-facts.md`, "Desktop app
   tool surface", so a later change on their side can be compared.
5. **Probe on real turns** before shipping (`realCLICallsOurWrapUp` as the pattern): the default model and
   Haiku at least, checking calls, ordering and the closing message.

## Remote Control (ADR 0064)

- Headless: `HeadlessRunner.setRemoteControl(_:)` sends the hidden `remote_control` control request and
  returns a `RemoteControlLink` (the claude.ai `session_url`). `bridge_state` lines decode to
  `HeadlessEvent.bridgeState`, kept as `SessionRuntime.bridge`. The capability is `.remoteControl`; the app reaches it through the driver's
  `remoteControl` part (`HarnessRemoteControl`).
- `control_cancel_request` decodes to `HeadlessEvent.controlCancel`: the request (an approval answered on
  claude.ai or the phone) leaves `pendingRequests`, and the card goes away.
- `RemoteControlCoordinator.wanted` keeps it on across restarts: its `processStarted` re-enables it after any start, and the
  app restarts an idle process it stopped itself (rewind, MCP change). The terminal Strategy gets
  `--remote-control` while it's on.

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
- **Nothing renders twice, nothing jumps:** an in-flight message keeps its content blocks by index. The
  outline builder counts the lines read per `message.id` (`recentMessageLines`; the stream's `api_message_id`
  equals it, cli-facts); blocks whose line is in the file are hidden, and the message is dropped once every
  block has ended and is written and the message has ended (`message_stop`; between two blocks every block
  so far can be written while the next hasn't started), or a later message has lines. While the transcript
  ends in an open tool run, thinking and tool calls before the message's first text aren't shown live: they
  join that run when written, without a row of their own (`joinsOpenRun`). In-flight blocks are drawn with the views of the rows
  that replace them (thinking as a collapsed "Thinking" run, a tool call as its tool run, text as Markdown),
  and the last one that draws something keeps the
  hidden room of the reply's hover bar (a text block that started but has no text yet draws nothing), while the transcript's last row hides its own bar; the prompt just
  sent keeps the room of the prompt's bar. So a swap doesn't change any height. The prompt shows until a new
  prompt row appears. Following the end scrolls to the document's end (`scrollToEnd`), not to the last row:
  `scrollRowToVisible` only shows the top of a row taller than the viewport.
- Process services (`ProcessSupervisor`, `RunnerPool`, `FileSessionLock`) are created on first use. At
  launch the app runs `reapOnLaunch()` then `audit()`; neither spawns anything. Before the first spawn,
  `RunnerServices.ready()` reads the `PATH` of the user's shell once when the app has launchd's bare one
  (`LoginShellResolver`: `$SHELL -l -i -c`, `printenv PATH` between markers, 10 s timeout, group killed after; the one an
  earlier launch saved in `shell-path.json` is used at once, and the shell read 5 s later; `ready(for:)` reads it first when that harness's CLI isn't on the saved one) and
  every child gets it, `!` commands included (then as `$SHELL -c`); other variables stay the app's (ADR 0171). `claude` is located on that
  PATH, then in `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`.
- A new Session gets its ID up front (`SessionLaunch.newSession()`); its JSONL path is predicted from the
  cwd encoding, and nothing runs until the first prompt.
- The composer is an `NSTextView`: Return sends, Shift/Option-Return adds a line, Esc interrupts (the
  control message, never SIGINT). A Session whose live process belongs to someone else is view-only.
- Approval, question and plan cards are inline rows after the transcript, never modals. A tool card shows
  what will run (command, file, edit preview; its start, with "Show all" when cut, `ApprovalPreview`), the reason (the text streamed before the request, or Bash's
  description), and Deny, then at the end of the row Always Allow / Allow for This Session / Allow Once (ADR 0188). "This session" and "always"
  reply with the request's own `permission_suggestions` for that destination (`updatedPermissions`,
  verified for `session`, cli-facts). "Always Allow" lets the CLI write the suggestion's settings file
  (usually the repo's `.claude/settings.local.json`); the app itself writes nothing (kept, @Dyqmin).

## Strategy switching and Attention in the UI (M1b step 15, M1c step 17)

- "Open in Terminal" (⌘J, the header's Terminal button; ADR 0090) works between turns only: it shuts down the headless
  process, then starts `EmbeddedTerminalRunner` with `--resume` (or `--session-id` if no JSONL exists yet)
  and flips the `mainSurface` toggle to the terminal. "Back to Native" stops the TUI; the next prompt
  resumes headless. Both Runners use the same lock and pool. A launching state shows while the TUI starts.
- `SessionLifecycle` (AppUI/Runtime, ADR 0233) says where a Session's process is: stopped, starting, running or stopping, and with which Strategy.
  Every start goes through it. One Strategy's start is refused while the other's is under way, and a headless one while the terminal runs; two of the
  same are one. While a process stops, whoever stops it (`SessionRunner.isStopping`), a start waits and makes a new one. A
  terminal closed while it starts is stopped once it's up. While the Session is rewound a start waits too, and fails if the rewind does (ADR 0233).
- Setting **"Use the terminal by default"** (Settings window, app UserDefaults): selecting a Session shows
  the terminal surface; the process is spawned on demand with "Open in Terminal".
- `AttentionStore.state(of:)` merges every signal: headless pending requests (needs you), headless turns
  (working), terminal program status (`TerminalAttentionCenter`), and registry/JSONL activity for Sessions running
  elsewhere (working, then done-not-reviewed when it stops). Selecting a Session marks it reviewed. Sidebar rows read
  `shownState(of:)`, the same state as of the last `update` (ADR 0173).
- Stable order: sidebar rows sort by Attention group (needs you, working, done, idle), then by a frozen
  position assigned when the row is first seen. Nothing else reorders; "Re-sort by Recent Activity" in the
  context menu re-freezes.
- ⇧⌘J jumps to the next Session that needs you (ADR 0090). The Dock badge counts Sessions that need you, and a
  notification is posted only for "needs you" (not when you're already looking at that Session).

## Rewind and file checkpoints (ADR 0059)

- Headless spawns add `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` (`HeadlessCommand.environment`), through
  `SpawnRequest.addedEnvironment`, which is applied after the `CLAUDE_CODE_*` scrub. Without it `-p` saves no
  file checkpoints (cli-facts, "Rewind"). They also add `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`: without it `-p` on
  current models has no task tools, so no Task list (cli-facts, "Task lists"; ADR 0104).
- "Rewind Conversation and Code" first runs the driver's `fileRestore`, Claude Code's `FileRewind`: a one-off `claude -p --resume <id> --rewind-files
  <prompt uuid>` with stdin `/dev/null`, spawned through the supervisor (Marker, Ledger), 30 s timeout. Success
  is exit 0; otherwise the CLI's `Error: …` line is shown.
- The Session is held from before its idle process is stopped until the rewind is over (`SessionLifecycle.rewind`, ADR 0233): nothing starts beside the
  restore. Whether it worked or not, a process it stopped is started again if Remote Control is on, once the hold is over. The next prompt starts
  `.rewind`. Until a prompt is sent
  the Runner keeps `.rewind` as its `nextLaunch`; after that, `.resume`.


## Testing the live transcript without the real CLI

The simulator (ADR 0076, 0077) replays **recordings of real headless turns**; they are the one description of
how the CLI behaves. Real recordings stay on the machine that made them; what is committed is derived from
them and holds no content. `scripts/sim/`:
- `recordings/<scenario>.jsonl` (gitignored, local only): one turn each (header, then `stdin` / `stdout` /
  `stderr` / `jsonl` / `eof` / `exit` steps with ms offsets, raw lines). Scenarios: `thinking`, `plain`,
  `short`, `tools`, `approval`, `interrupt`. Hand-made scenarios use the same format.
- `schema/claude-code/` (committed, made by `derive-schema`): `schema.json` (every event kind with its field
  names and types; per scenario the event sequence, ordering outcomes and gaps) and one **skeleton** per
  scenario: the recording with the same events, fields, order and timing, but filler text of the same length
  and Markdown shape (deltas still add up to the final text), synthetic IDs, a fixed date and neutral usage
  values (`skeleton.py`, the profile's `skeleton` section). Derived 2026-11-30 from CLI 2.1.332 (Sonnet).
- `profiles/claude-code.json`: everything Claude-specific (launch, transcript paths, messages, kinds of lines,
  volatile fields, redactions, drift signatures and ordering rules, scenarios). `simlib.py`, `recorder.py`
  and the scripts below know nothing else about Claude.
- `selftest`: replays every skeleton (and every local recording, if any) through the replayer and checks
  lines, order, rewriting, gates, interrupts, seeding and the privacy of the committed files. No model call.

`scripts/fake-claude` is the replayer and stands in for `claude -p`: `[sim:NAME]` in the prompt picks a
recording (default `thinking`): the local one if there is one, else the skeleton, so a fresh clone works; its stdout lines and transcript appends replay with the recorded timing
(`FAKE_CLAUDE_SPEED` scales it), IDs, session, cwd, timestamps and the prompt text are rewritten, approvals wait
for the app's answer and a recorded interrupt for the app's Esc, other control requests get success, and an
interrupt in a recording without one plays the end of `interrupt`. It never writes under `~/.claude`
(`$FAKE_CLAUDE_PROJECTS`, else `projects/` next to the executable). `fake-claude --seed CWD [--turns N]` makes
a Session to open. Run the app against it with `-claudeExecutable <fake> -claudeProjectsPath <its projects
folder>`, add `-scrollTracePath FILE` for a trace of the transcript's scroll position (one sample per
committed display pass), and check it with `scripts/scroll-trace-check FILE`: it reports content moving down,
the document shrinking while the end is followed, and the end no longer followed.
`scripts/dev/scratch-app` wraps it: `build` (an isolated scratch copy with its own bundle ID), `sim` (seed a fake
Session and open it), `run "PROMPT" SECONDS TAG` (send it, record window frames and the trace, check it),
`quit` (also deletes the build, over 2 GB, and the seeded data; recordings and the trace stay).
Always end with `quit`. Keystrokes go only to the scratch app while it's frontmost (`scripts/dev/key.sh`); screenshots are of
its window only. On 2026-11-30 `thinking`, `plain`, `short`, `tools` and `interrupt` (Esc sent during the run)
showed 0 jumps; `approval` shows one when Allow removes the card (review-notes). Trace lines also name the row
at the top of the reading area (`top`, `topY`), so a resize that loses the reading position shows as a number.

`scripts/dev/perf` measures Release builds of two commits on the same synthetic Sessions (`compare A B`: launch,
idle CPU, a scroll sweep, 120 window resizes, memory) and prints a table; `stream` measures one fake turn from Enter
to its end (`long`: a reply four times as long) as CPU time, instructions and energy (`perf-tools/rusage`; compare
instructions and energy, since macOS moves lighter work to efficiency cores, where it takes longer), `drift`
checks the reading position across resizes, `smooth` counts missed frames while scrolling at a steady pace through accessibility, `scroll` does it from inside
the app (`-scrollBenchPath`, a step per display frame) in four passes (rows never shown, the same way again, back, and 100 rows
with everything cached; the bench Session has more rows than the transcript keeps decoded) and says what each pass decoded,
built and measured,
`resize` times a live resize (the app's `-resizeBenchPath`: AppKit's own live resize started in the app, no mouse
events; each step from the frame change to the committed display, split into layout and commit, the worst step and
where it fell, the start of the resize and its first step, and the end of the resize; `RESIZE_ARGS` sets the start width and the distance, and `-resizeBenchScroll F` starts F of the way down the
transcript and reports the row at its top before and after; `RESIZE_SESSION=long` opens the Session with real-sized
replies between tool steps, `make-fixtures --long`, and `RESIZE_SESSION=<id>` any Session, such as a longer one from
`make-fixtures --long DIR 600`), `switch` times switching Sessions (the app's `-switchBenchPath`: `AppModel.select`
called in turn on a short, the bench and the long Session, five rounds; each switch from the selection to the first
frame that shows the new transcript's rows, the first visit of each Session apart, the longest frame gap and the CPU
time; `SWITCH_SESSIONS` takes other IDs), and `profile` attaches Time Profiler and aggregates it
(`perf-tools/`). Run it before and after UI work that could cost something. Its copies run beside the user's own
copy of the app: `-viewOnlyCopy YES` takes no instance lock, so such a copy never reaps or audits processes. Missed frames come from the app itself: `-frameLogPath FILE` logs, once a second, the frames the
transcript's display link got, the vsyncs it missed (the main thread busy past a frame's deadline) and the longest
gap. System-wide tracing (Instruments' Animation Hitches) isn't used: a recording that hung once filled the disk.
The script refuses to start with less than 20 GB free, kills any step past its time limit, deletes raw traces and a
commit's build folder once used, and `clean` removes the rest.

`scripts/record-claude SCENARIO...|--all` records real turns (model calls: usage limits on a subscription,
billed with an API key; scratch folder outside the repo, `--safe-mode`, scrubbed to `/Users/test/...`,
redacted, IDs and signatures made synthetic, privacy-checked, then `claude purge`) into the local folder;
`scripts/sim/derive-schema` then refreshes the committed schema and skeletons (privacy-checked before writing).
`scripts/check-claude-drift` records one fresh turn and reports structural differences from the committed
skeletons (event kinds, field names, ordering rules); `--from FILE` compares an existing recording without a
model call.
