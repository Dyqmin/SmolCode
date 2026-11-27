# Processes

Spawn wrapper (`posix_spawn` + SETPGROUP, `forkpty`), Marker, Ledger, audit, reaper. Read
[process-lifecycle](../../../../docs/architecture/process-lifecycle.md) first. Never touch a process that doesn't carry the Marker.
