---
number: 0077
title: Real recordings stay local; the repo holds a schema and content-free skeletons derived from them
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, CLAUDE.md]
---
## Context

ADR 0076 committed the simulator's recordings of real `claude -p` turns, scrubbed and redacted. The repo is to
be published as open source. Raw logs always carry something new to scrub: after paths, the email, the account
and org IDs, the first committed recordings still held API request and message IDs and thinking signatures
(traceable to the account server-side), a tool input streamed in pieces kept the scratch folder's temp path
(split across deltas, so no single line matched the scrub), and the rate-limit event carries the account's
usage. Scrubbing is a deny list that has to be right every time the CLI adds a field.

## Decision

Everything in ADR 0076 stands except where recordings live and what the repo holds:

- **Real recordings are local only.** `scripts/sim/recordings/` is gitignored; `scripts/record-claude` writes
  there (still scrubbed, IDs made synthetic, privacy-checked, purged). They were removed from history before the
  first push.
- **The repo holds what is derived from them**, written by `scripts/sim/derive-schema` into
  `scripts/sim/schema/<harness>/`:
  - `schema.json`: every event kind (by the profile's signature fields) with its field names and JSON types,
    and per scenario the event sequence (run-length), step counts, duration, and the ordering rules' outcomes
    with their gaps. Names, types, counts and times only.
  - `<scenario>.jsonl`, a **skeleton** per recording (`scripts/sim/skeleton.py`, profile section
    `skeleton`): the same steps, events, fields, order and timing, with every string at a content key (reply
    text, thinking, prompts, tool results, attachments) replaced by filler of the same length and shape
    (letters from a fixed lorem stream by position; spaces, newlines, digits and Markdown kept; a stream
    delta uses its offset in the block, so deltas still add up to the final text), IDs synthetic, timestamps
    on a fixed base date, usage values and machine details neutral.
  `derive-schema` refuses to write anything that fails the privacy check.
- **The replayer uses a local recording if there is one, else the skeleton** of that name, so a fresh clone
  can test the live transcript with no model call and no account. The drift check compares a fresh turn with
  the committed skeletons, so its answer is the same on every machine.
- **Checks**: `RecordingPrivacyTests` and `scripts/sim/selftest` check the committed files (home path, user
  name, full-name words, paths outside `/Users/test`, real-looking IDs, signatures), each over the raw text and
  over every streamed field's fragments joined; the recorder scrubs a tool input's fragments joined too. The
  selftest replays the skeletons, and local recordings too when present.

## Consequences

- Nothing a model wrote, nothing about the account, and no real ID is in the repo; the committed files show
  the CLI's protocol shape and timing, which are public behavior.
- Refreshing after a CLI change is two steps: `scripts/record-claude --all` (6 real turns), then
  `scripts/sim/derive-schema`, and commit `scripts/sim/schema/`.
- Skeleton text reads as gibberish and code fences lose their real language tag; layout, line breaks and the
  delta-to-transcript swap match the recording. A jump that depends on the exact words needs a local recording.
- The profile now carries three privacy layers (redact, anonymize, skeleton); a new content-bearing field the
  skeleton's content keys miss would pass through, so new fields reported by the drift check need a look
  before re-deriving.
