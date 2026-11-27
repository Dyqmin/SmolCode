# Process lifecycle

Modules: `Processes` (mechanics), `Runners` (policy), `Diagnostics` (views). ADRs:
[0010](../decisions/0010-process-groups-marker-ledger-audit-reaper.md),
[0011](../decisions/0011-idle-timeout-and-concurrency-limit.md), [0012](../decisions/0012-memory-budget.md).

Goal: a `claude` process exists only while a Session is actively run, and **no process the app started ever
outlives its purpose**, including after a crash of the app.

## Spawning

- Headless: `posix_spawn` with `POSIX_SPAWN_SETPGROUP` and pgid 0, so each Session is its own process
  group. Foundation's `Process` doesn't expose this cleanly, so `Processes` has a thin wrapper.
- Terminal: `forkpty`. The child calls `setsid`, which makes `claude` a session leader and process group
  leader. Closing the PTY master sends SIGHUP.
- stdin is always connected (a pipe or the PTY, otherwise `/dev/null`). In text mode `claude -p` waits 3 s for
  stdin data that never comes (see [cli-facts](cli-facts.md)).
- **Scrub the environment:** remove every inherited `CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`,
  `CLAUDE_EFFORT` and `AI_AGENT` variable before spawning. If the app was launched from inside a Claude Code
  session (common during development), they disable transcript saving and registry entries in the child
  (see [cli-facts](cli-facts.md)). Then add the Marker.
- Resolve the `claude` executable once (the login shell's `PATH`, then `~/.local/bin/claude`) and record its
  version in diagnostics.
- **Marker:** every spawn sets `APPNAME_SESSION=<session-id>` (`AppIdentity.sessionMarkerEnvironmentKey`).
  Children (MCP servers, tool subprocesses) inherit it, even after being reparented to launchd.

## Ledger

`~/Library/Application Support/AppName/ledger.sqlite` (or a table in the index DB). One row per spawn:
`(session, pgid, pid, startTime)`. Written **before** the Runner reports `running`; removed only on
**confirmed** exit (waitpid status, or the pid is gone).

## Shutdown

1. `killpg(pgid, SIGTERM)`
2. Wait about 2 s (poll or use a kqueue `EVFILT_PROC` `NOTE_EXIT`)
3. `killpg(pgid, SIGKILL)` if anything remains
4. Confirm the exit, then remove the Ledger entry

For the terminal Strategy, closing the PTY master first (SIGHUP) is step 0.

## Audit

Periodically (every ~60 s, and after each shutdown) list the user's processes with `sysctl(KERN_PROC_UID)`,
read each one's environment via `KERN_PROCARGS2`, and collect those carrying the Marker. Compare against the
Ledger:

- Marked process, Session in the Ledger: expected.
- Marked process with no Ledger entry, or whose Session has no live Runner: a **leak**. Kill its process
  group, log it, and show it in the debug view.

Processes without the Marker are never touched. That includes the user's own terminal sessions and the CLI's
own `--bg` background sessions.

## Reaper on launch

On app start, before anything else spawns: for each Ledger entry left over from a crash, check that the pid
is alive **and** its start time matches (`kinfo_proc.kp_proc.p_starttime`), to avoid PID reuse. Kill it if
so. Drop the entry either way. Then run one audit.

## Idle timeout

A Session whose Runner has been idle (no turn in progress, no terminal input) for a few minutes (default 5,
configurable) is shut down. Resuming is cheap (`--resume`) and doesn't affect the server-side prompt cache.
The Cache ring shows warmth independently of process state.

## Concurrency limit

At most N running Sessions (default 4, configurable). Starting one more stops the **least recently used
idle** Session. If all N are busy, the user is asked; nothing busy is ever killed silently.

## Monitoring

`claude` processes are not capped (we can't control their cost), but every spawn and exit is recorded. The
debug view shows the app's own `phys_footprint` and, for each Session's process group, its age and total
footprint (`proc_pid_rusage` with `RUSAGE_INFO_V4`, `ri_phys_footprint`, summed over the group).
