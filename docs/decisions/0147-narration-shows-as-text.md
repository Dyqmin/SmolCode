---
number: 0147
title: Narration, stored as thinking with text under thinkingDisplay updates, shows as the agent's text
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

A `thinking` block with text on an `assistant` line with `thinkingDisplay: "updates"` is **narration** and is
decoded as a `text` block, both in the metadata pass (`BlockHead.type`) and in the full decode
(`ContentBlock.text`): `RawEnvelope.narrates`. It ends the step group and shows as prose, exactly where the
desktop app shows it. Empty thinking keeps getting no step; thinking with text under any other display (or
none, old transcripts) stays thinking.

The live stream does the same: a `thinking_delta` with text in a message whose events carry
`thinking_display: "updates"` turns its in-flight block into a text block (`SessionRuntime`).

## Why

The desktop app showed short paragraphs between tool groups that we hid: the CLI writes them as thinking
blocks (cli-facts, "Narration is stored as thinking"), so we put them in step groups as "Thinking" or merged
groups across them. Long turns lost most of their explanation, and groups read "Ran 10 commands" where the
desktop app shows three groups with the reasons between them.

## Alternatives considered

- **Read the signature's `narration` tag:** exact, but it decodes an opaque, signed blob that may change
  format. `thinkingDisplay` is a plain field and matched the tag on every block we checked.
- **A separate `.narration` block kind:** nothing renders it differently from text, in the desktop app either.
