---
number: 0076
title: Recordings of real headless turns are the one description of how the CLI behaves; a harness profile, a recorder, a replayer and a drift check work from them
status: superseded by 0077
date: 2026-11-30
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, CLAUDE.md]
---
## Context

Headless `claude -p` is the main mode (ADR 0027), and the CLI changes often. The stream-json protocol was
written out by hand in three places (the Runners decoders, `scripts/make-fixtures`, `scripts/fake-claude`), so
a new event or a changed field went unnoticed, and every streaming bug so far came from a CLI timing or
ordering detail. The hand-written fake also encoded a wrong one: it wrote each block's transcript line before
the block's `content_block_stop`, while the real CLI (2.1.332) writes all of a message's lines together just
after `message_stop` (cli-facts, "Recordings and drift check").

## Decision

**Recordings are the description.** A recording is one turn in one JSONL file
(`scripts/sim/recordings/<scenario>.jsonl`): a header (`harness`, `cli_version`, `date`, `scenario`, scrubbed
`cwd`, `session`, `args`, `prompt`), then ordered steps with time offsets in ms: `stdin` (what the driver sent),
`stdout` (a line the CLI printed), `stderr`, `jsonl` (a line appended to the transcript), `eof` (stdin closed),
`exit`. Lines are stored raw; the format never interprets them. Hand-made scenarios are recordings too.

**One harness profile knows the shapes** (`scripts/sim/profiles/claude-code.json`): launch arguments and
session flags, the environment scrub, where transcripts live and how the cwd is encoded, the parent chain,
the messages a driver sends (prompt, interrupt, success, allow), which stdin/stdout lines are which kind, the
volatile fields (IDs, timestamps; rewritten on replay, ignored by drift), redactions, signature fields and
ordering rules for drift, and the scenarios. `scripts/sim/simlib.py`, the recorder, replayer and drift check
are harness-agnostic. Only the Claude profile is built; Codex app-server and Pi RPC (JSON over stdio) would fit
the same `stdio-jsonl` transport; opencode serves HTTP + SSE and would need a second transport.

**Recorder** (`scripts/record-claude`): runs a real turn in a scratch folder outside the repo with
`--safe-mode --strict-mcp-config` and a neutral prompt, drives it from the profile (answers approvals,
interrupts after N text deltas), watches the transcript file (1 ms polling), scrubs the scratch path, home and
user name to `/Users/test/...`, replaces every UUID, API request/message/tool ID and thinking signature with a
synthetic value, applies the profile's redactions (account and org IDs, the email in
`session_context`, skill listings, the system prompt snapshot, the init event's commands, skills and
plugins), refuses to write a recording that still holds private markers, and purges (`claude purge --dry-run`,
then `-y`). Scenarios: `thinking`, `plain`, `short`, `tools`, `approval`, `interrupt`.

**Replayer** (`scripts/fake-claude`, same surface as before: `-claudeExecutable`, `--seed CWD [--turns N]`,
`[sim:NAME]`, `FAKE_CLAUDE_SPEED`): replays a recording's stdout and transcript lines with the recorded relative
timing, rewriting every ID found at a profile-listed key (consistently), the session, the cwd, timestamps and
the recorded prompt text (to the app's). A recorded stdin step is a gate: an approval waits for the app's
answer, an interrupt for the app's interrupt. Control requests not in the recording get success; an interrupt
in a recording without one plays the end of the `interrupt` recording as the end of the current message.
Events it doesn't understand pass through. A line whose parent isn't in the transcript hangs off the last
line, so seeded and resumed Sessions stay one chain.

**Drift check** (`scripts/check-claude-drift`): records one fresh turn (default `thinking`) with the installed
CLI and compares, ignoring values and volatile fields: event kinds by signature, field names per kind (open
maps like tool inputs aren't descended), and the profile's ordering rules (outcome sets; closer than 3 ms is a
tie). Findings go to cli-facts; headless problems are reported to Dominik (CLAUDE.md).

**Checks**: `scripts/sim/selftest` replays every recording through the replayer (lines, order, rewriting,
gates, fallback interrupt, unknown control requests, seeding); `RecordingPrivacyTests` (RunnersTests) fails
on this machine's home path, user name or full-name words, or any real-looking ID or signature, in any
recording.

## Consequences

- A CLI change shows up as a drift report, and refreshing the description is `scripts/record-claude --all`
  (6 real turns, Sonnet; on a subscription they count against usage limits, with an API key they're billed).
  The recordings are committed; nothing personal or traceable is in them: IDs and signatures are synthetic.
- The live-transcript check now runs against real timing. It found that the in-flight row gave the action bar
  room to a started-but-empty text block, shrinking the reply by 30 pt between thinking and text (fixed).
- Recordings use `--safe-mode`, so they lack what the user's setup adds (`init.memory_paths`, CLAUDE.md
  attachments); the drift check run without it reports `memory_paths` as new.
- The replayer doesn't model deny (an approval continues as recorded) or branching; a different reply needs a
  different recording.
- **Follow-up (not now):** move the Swift unit-test streams (`scripts/make-fixtures` "streams") onto
  recordings, so the decoders' tests and the replayer share one description.
