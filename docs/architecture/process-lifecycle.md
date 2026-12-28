# Process lifecycle

Modules: `Processes` (mechanics), `Runners` (policy), `Diagnostics` (views). ADRs:
[0010](../decisions/0010-process-groups-marker-ledger-audit-reaper.md),
[0011](../decisions/0011-idle-timeout-and-concurrency-limit.md), [0012](../decisions/0012-memory-budget.md).

Goal: a `claude` process exists only while a Session is actively run, and **no process the app started ever
outlives its purpose**, including after a crash of the app.

## Spawning

Code: `PosixSpawner` (`ProcessSpawning`) spawns; `ProcessSupervisor` (an actor) owns the Ledger, shutdown,
audit and reaper on top of it. `SpawnRequest.io` (`SpawnIO`) selects how the streams are connected:
`.pipes(stdin:)` (headless) or `.pty(columns:rows:)` (terminal Strategy), which gives `ProcessIO.pty(master:)`.
Everything after the spawn (Ledger, shutdown, audit) is shared.

Shell commands from the composer (`!`, ADR 0068) use the same path with their own ID (`shell-<uuid>`) and
`.pipes(stdin: .nullDevice)`: Marker, Ledger, Stop by process group, reaped after a crash. Whatever they
leave in the background is stopped when they end. Quitting stops them too, and starts no more (`ShellCommandStore.stopAll`).

- Headless: `posix_spawn` with `POSIX_SPAWN_SETPGROUP` and pgid 0, so each Session is its own process
  group. Foundation's `Process` doesn't expose this cleanly, so `Processes` has a thin wrapper. It also sets
  `POSIX_SPAWN_CLOEXEC_DEFAULT` (the child inherits only fds 0–2), default dispositions for every signal and
  an empty signal mask, and the working directory via `posix_spawn_file_actions_addchdir`.
- Terminal: `forkpty`. The child calls `setsid`, which makes `claude` a session leader and process group
  leader (pgid == pid, like the headless path), with the PTY as controlling terminal and stdin/stdout/stderr.
  The child then execs with `posix_spawn(POSIX_SPAWN_SETEXEC)`, so the same rules apply as for headless:
  `CLOEXEC_DEFAULT` (only fds 0–2 survive), default signal dispositions, an empty mask, `addchdir`. No
  `SETPGROUP` (a session leader can't change group). All C strings and spawn attributes are built before the
  fork; the child makes only the exec call. The child can't report an exec failure, so the spawner checks the
  executable (`X_OK`) and the working directory first; a late failure exits 127.
- The PTY master (`PseudoTerminal`) is non-blocking and close-on-exec, and owns its descriptor: `write`,
  `resize(columns:rows:)` (`TIOCSWINSZ`, the kernel sends SIGWINCH), `windowSize`, `foregroundProcessGroup`
  and `close()` are thread-safe. `startReading` reads on a dispatch source; the descriptor is closed only
  after the source is cancelled (by `close()` or when the child side hangs up, EIO), so a closed descriptor
  number is never reused under a pending read or write. Closing the master sends SIGHUP.
- stdin is always connected (a pipe or the PTY, otherwise `/dev/null`). In text mode `claude -p` waits 3 s for
  stdin data that never comes (see [cli-facts](cli-facts.md)). stdout and stderr are pipes.
- **Scrub the environment:** remove every inherited `CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`,
  `CLAUDE_EFFORT`, `AI_AGENT` and `CLAUDE_CONFIG_DIR` variable before spawning. If the app was launched from
  inside a Claude Code session (common during development), they disable transcript saving and registry
  entries in the child (see [cli-facts](cli-facts.md)). Then add the Session's Account's `CLAUDE_CONFIG_DIR`
  (none for the Default Account; ADR 0109), or `CODEX_HOME` for Codex (always; ADR 0228), and the Marker. Code: `SpawnEnvironment`, `ClaudeConfigFolder`.
  Login and provider variables are exempt (`CredentialEnvironment`: `CLAUDE_CODE_OAUTH_TOKEN`,
  `CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`, and the `ANTHROPIC_` keys the prefix never touched):
  they pass through as in the terminal, and the app warns that they override every Account.
- Read the `PATH` of the user's shell once, before the first spawn, and give it to every child (ADR 0171;
  a `PATH` saved by an earlier launch spares the wait, and the shell is read in the background after it);
  resolve the `claude` executable on its `PATH` (then `~/.local/bin/claude` and other known places) and record its
  version in diagnostics.
- **Marker:** every spawn sets `SMOLCODE_SESSION=<session-id>` (`AppIdentity.sessionMarkerEnvironmentKey`).
  Children (MCP servers, tool subprocesses) inherit it, even after being reparented to launchd. The audit
  also matches the Marker of earlier builds (`AppIdentity.legacySessionMarkerEnvironmentKeys`, ADR 0080).
- **Exit observation:** a small dedicated thread per process blocks in `waitpid(pid)` and reaps it
  (`SpawnedProcess.waitForExit()` returns the `ExitStatus`). The start time (`p_starttime`) is read right
  after the spawn, before that thread can reap the child.

## Ledger

`~/Library/Application Support/SmolCode/ledger.json` (`FileProcessLedger`; the app passes the folder), a JSON
array rewritten atomically on every change. It's tiny (one row per running Session), so it doesn't need
SQLite. One row per spawn: `(session, pgid, pid, startTime)`. Written **before** `start` returns (so before
the Runner reports `running`); removed only on **confirmed** exit (the waitpid status). An unreadable file
reads as empty; the audit still finds those processes by Marker.

## Shutdown

1. `killpg(pgid, SIGTERM)`
2. Wait about 2 s (`gracePeriod`, injectable), polling `killpg(pgid, 0)` every 20 ms
3. `killpg(pgid, SIGKILL)` if anything remains
4. Confirm the exit (waitpid), then remove the Ledger entry
5. Kill marked processes of that Session that left the group (the audit after a shutdown, scoped to it)

When the group leader exits on its own, steps 1–5 run for whatever is left in its group: children never
outlive the Session's `claude`.

For the terminal Strategy, closing the PTY master first (SIGHUP) is step 0, followed by up to 1 s for the
exit (`SupervisedTerminalLauncher.hangUpGrace`) before step 1.

**Quitting the app:** `AppLifecycleDelegate.applicationShouldTerminate` holds the quit
(`.terminateLater`) while `RunnerPool.shutdownAll()` shuts every Runner down in parallel, for at most 4 s.
From then on the pool starts nothing (`RunnerPoolError.closing`), and a process that was on its way is stopped as soon as it's there.
A file restore that runs (`FileRewind`, not a Runner's process) isn't stopped but waited for (`SessionLifecycle.rewindsEnded`), as stopping it leaves the
files half restored; none starts any more. It usually takes well under a second (cli-facts, "Rewind"). One that needs longer than the 4 s goes on without the app.
Its rewind of the conversation is lost with the app: the files are as they were, the conversation is whole.
Anything still alive after that is the reaper's job on the next launch. Nothing waits when nothing was
spawned.

**Starting again while it stops:** a start waits until the old process is gone (`SessionLifecycle`, ADR 0233), so a prompt never goes to one that's
ending. `RunnerPool.remove` leaves a Session alone that has started again since. Several may wait for one stop: `shutdown` ends the process that ran
when it was called, never a later one (`ShutdownContractTests`). A start also waits while a rewind stops the process and restores files (ADR 0233).

## Audit

Periodically (every ~60 s, and after each shutdown) list the user's processes with `sysctl(KERN_PROC_UID)`,
read each one's environment via `KERN_PROCARGS2`, and collect those carrying the Marker. Compare against the
Ledger (and the Sessions being started or running in this app run):

- Marked process, Session in the Ledger: expected.
- Marked process with no Ledger entry, or whose Session has no live Runner: a **leak**. Kill it, log it, and
  show it in the debug view.

Leaks are killed **per pid** (SIGTERM, grace, SIGKILL), each re-checked against its start time before every
signal, rather than by process group: a leaked process's group may hold processes without the Marker.

Processes without the Marker are never touched. That includes the user's own terminal sessions and the CLI's
own `--bg` background sessions.

**Limitation (macOS 27.2):** `KERN_PROCARGS2` (and so `ps -E`) returns no environment for a process running a
binary from a SIP-protected system path (`/bin/sh`, `/bin/bash`, `/bin/sleep`, `/usr/bin/perl`, …), even one
of our own. The same binary copied elsewhere shows it. So the audit can't see marked system binaries (for
example the shells the Bash tool starts); it does see `claude`, `node`, Homebrew tools and the like. Within a
live Session the process group still covers them; a system binary that both left the group and outlived it
is not found. Accepted as is (no unmarked-process fallback, ADR 0010).

## Reaper on launch

On app start, before anything else spawns: for each Ledger entry left over from a crash, check that the pid
is alive **and** its start time matches (`kinfo_proc.kp_proc.p_starttime`), to avoid PID reuse. Kill its
group if so (pid == pgid and the start time matched, so the group is ours). Drop the entry either way. Then
run one audit (`reapOnLaunch()` then `audit()`).

Only one copy of the app reaps and audits ([ADR 0031](../decisions/0031-single-app-instance.md)): at launch
it takes an exclusive `flock` on `instance.lock` in the support folder (`InstanceLock`), held until exit.
A second copy brings the first to the front and quits, or shows "already open" if it can't find it. It
never reaps, audits or enables "Audit Now", because both would kill the first copy's processes.

## Idle timeout

Code: `RunnerPolicy.idleTimedOut` applied by `RunnerPool.sweep()` (module Runners, see
[runners](runners.md)).

A Session whose Runner has been idle (no turn in progress, no terminal input) for a few minutes (default 5,
configurable) is shut down. Resuming is cheap (`--resume`) and doesn't affect the server-side prompt cache.
The Cache ring shows warmth independently of process state. A Session with Remote Control on is **pinned**
(`RunnerPool.pinned`): never timed out or evicted while idle, since closing it would end Remote Control
(ADR 0064). So is one whose agent left commands running (`SessionRunner.hasRunningCommands`, ADR 0225): they'd end with it.

## Short-lived helper processes

Not Sessions, so outside the pool, the idle timeout and the concurrency limit, but spawned through the same
supervisor (process group, Marker, Ledger), so the audit and the reaper see them. Each one starts only on a click
and gets a fresh random Marker value:

- `UsageCheck`: `claude -p /usage`, exits by itself (ADR 0052).
- `MCPHelperProcess` (ADR 0135): a prompt-less `claude -p` in stream-json for MCP status and sign-in, when the
  Session has no running process. It is stopped once its check is done and no sign-in waits on it (a sign-in
  waits at most 5 minutes), and on quit (`prepareToQuit`), also when it's still starting; from then on none starts.
- `MCPConfigCommand` (ADR 0130): `claude mcp add-json / remove / logout`, exits by itself (30 s watchdog).

## Terminal tabs

Plain shells in the side pane (`ShellTerminal`, module Runners; ADR 0197), started only by a click or a shortcut. Same path as
the terminal Strategy (`forkpty`, SIGHUP first on close) with an ID of their own (`terminal-<uuid>`): Marker, Ledger, reaped after a
crash. Outside the pool: no idle timeout, not counted in the limit. The shell is `$SHELL -l` with the app's own environment, not the
resolved `PATH`: it reads its startup files itself. An interactive shell gives each job a process group of its own, which
SIGHUP reaches through the shell; one that escapes it is found by its Marker. Each ends when its tab closes, when the shell exits,
when a new Session is left before its first prompt, or on quit (`prepareToQuit`).

## Concurrency limit

A nested Session (ADR 0205) that finds every slot busy waits and starts when a turn ends (`NestedSessionCoordinator.settle`). Its
report may start its idle parent's process again; never while the app quits (`RunnerPool.isClosing`).

Code: `RunnerPolicy.admit` applied by `RunnerPool.start` (`RunnerPoolError.atCapacity` when all are busy).

At most N running Sessions (default 4, configurable). Starting one more stops the **least recently used
idle** Session. If all N are busy, the start fails and says so; nothing busy is ever killed silently.

## Monitoring

`claude` processes are not capped (we can't control their cost), but every spawn and exit is recorded. The
debug view shows the app's own `phys_footprint` and, for each Session's process group, its age and total
footprint (`proc_pid_rusage` with `RUSAGE_INFO_V4`, `ri_phys_footprint`, summed over the group).

## Debug view (M1c step 21)

The Debug panel (View › Show Debug, ⌥⌘I; a `SidePanel` beside the Session, ADR 0193) shows the app's `phys_footprint`, each Ledger process group
(live members, summed footprint via `proc_pid_rusage`, age), the Ledger rows, the last reap/audit result
with an "Audit Now" button, and the open Session's unsupported JSONL rows (raw JSON on demand, and a toggle
to show them in the transcript). It refreshes every 2 s only while open.
