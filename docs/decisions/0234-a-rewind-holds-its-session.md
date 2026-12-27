---
number: 0234
title: A rewind holds its Session until it's over, and a start meanwhile waits for it
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md]
---
## Context

A rewind stops the idle process, then restores the files with a second process on the same Session (ADR 0059), for up to 30 s. `SessionLifecycle`
(ADR 0233) knew the Session as stopped meanwhile. A prompt or the terminal could start in between: it worked on files that were being replaced, and in
the conversation as it was before the rewind.

## Decision

- **One more phase, rewinding,** from before the process is stopped until the next prompt would go on from the rewind, whether files are restored or not.
  `RewindCoordinator` runs its work through `SessionLifecycle.rewind`. It adds a row to ADR 0233's table:

  | Phase | Headless start | Terminal start | Rewind |
  |---|---|---|---|
  | rewinding | waits, then starts | waits, then starts | refused |

  A rewind is also refused while either Strategy starts, or the terminal has the Session.
- **If the rewind fails, whoever waited for it hears of that, and doesn't start.** A prompt goes back to the composer: it was written for what the rewind
  would have left.
- **The terminal still drops a rewind that waits for its prompt,** as ADR 0059 has it: "waits, then starts" is about the start only. A terminal opened
  after a successful rewind, also one that waited for it, continues the whole conversation (`RewindCoordinator.undo`). Restored files stay restored.
- The rest of ADR 0233 holds as it is.

## Alternatives considered

- **Refuse a start meanwhile:** simpler, but not only the user starts Sessions. A nested Session's message is dropped when its start is refused, and a goal
  is paused.
- **Start all the same after a failed restore:** the agent would go on with the old files and conversation, which the user has just asked to leave.
- **Hold only while files are restored:** a prompt that waited for the process to stop could go out before the rewind was noted, and miss it.
