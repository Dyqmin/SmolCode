---
number: 0010
title: Process groups, Marker env var, Ledger, audit and reaper
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/process-lifecycle.md, docs/architecture/runners.md, docs/architecture/cli-facts.md]
---
## Decision

Module Processes owns every spawn:

- Spawn via `posix_spawn` with `POSIX_SPAWN_SETPGROUP` (pgid 0) so each Session is its own process group; a
  thin wrapper, since Foundation's `Process` doesn't expose this. In the terminal Strategy, `forkpty` makes
  `claude` a session leader and closing the PTY master sends SIGHUP.
- Shutdown: `killpg(SIGTERM)`, wait ~2 s, `killpg(SIGKILL)`.
- Marker: every spawn sets `APPNAME_SESSION=<session-id>`; children (MCP servers, subprocesses) inherit it,
  even after reparenting to launchd.
- Ledger: every spawn records (session, pgid, pid, start time); confirmed exits remove the entry.
- Audit: periodically list the user's processes carrying the Marker (`sysctl` + `KERN_PROCARGS2`) and compare
  with the Ledger. Unexpected marked processes are leaks: kill and log.
- Reaper on launch: kill Ledger entries left by a crash, matching start time to avoid PID reuse.

New Sessions are spawned with `--session-id <uuid>`, so the Marker and Ledger carry the real Session ID from
the start. `~/.claude/sessions/<pid>.json` (pid, sessionId, procStart, status) is an extra, read-only source
for the session lock check (see [cli-facts](../architecture/cli-facts.md)).

## Why

- Children outliving `claude` (MCP servers especially) are the classic leak; process groups plus a
  Marker that survives reparenting let us find and kill them.
- The Ledger makes crash recovery deterministic.

## Replaces / alternatives considered

- **Foundation `Process` only**: rejected; no process group control.
- **Tracking by PID tree only**: rejected; reparented children escape it.
- **Relying on the CLI's own cleanup**: rejected; not guaranteed on crash or SIGKILL.
