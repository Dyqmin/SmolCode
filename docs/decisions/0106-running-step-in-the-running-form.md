---
number: 0106
title: A running step's description reads in the running form, by rules like the desktop app's
status: accepted
date: 2026-12-03
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

Amends ADR 0105's limit ("shown as written"). While a step runs, its `description` reads in the running form:
"Switch to master and pull latest from origin" → "Switching to master and pulling latest from origin".
`ActivityPhrase` (ReadModel) does it with rules, no model call:

- the first word must be a known verb (a list of ~200 command verbs, irregular forms in tables); "re-run"-style
  prefixes keep their dash; a word followed by "of" is a noun ("List of PRs"), all caps isn't a verb;
- verbs after "and" / "then" take the same form, unless a verb of their own follows within two words ("and
  check passes") or the word also reads as a noun ("and output");
- anything else stays as written.

It also gives the finished form ("Switched to …"), not used yet.

## Why

@Dyqmin asked how the desktop app does it. Its web code (read from its cache) uses these rules; it turns off
the CLI's own model-made labels (`tool_use_summary`, cli-facts "Step labels"). Rules keep the transcript
deterministic and cost nothing.

## Limits

- English only, like the desktop app.
- A description the rules don't know stays imperative while running.
