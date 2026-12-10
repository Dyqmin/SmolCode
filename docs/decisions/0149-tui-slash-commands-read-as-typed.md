---
number: 0149
title: Slash commands typed in the TUI read as the command typed, and their output as a quiet row
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

A user line made of the TUI's `<command-name>` / `<command-message>` / `<command-args>` tags shows as the
command the user typed, "/effort xhigh", in the prompt bubble (`SlashCommandText.clean`, part of
`PromptText.clean`, so titles and search read it the same way). It stays a prompt: a skill command is followed
by a turn, and the line alone doesn't tell a built-in from a skill.

A `<local-command-stdout>` (or `stderr`) line is not a prompt (`EntryMetadata.isCommandOutput`): it becomes a
`.commandOutput` row under the prompt, right-aligned, secondary, at most four lines until clicked. Empty
output has no row.

## Why

Sessions continued from the TUI showed the raw tags as prompts, and the command's output as a second prompt
the user never typed.

## Alternatives considered

- **Hide both:** the command changed the Session (effort, model, a cleared context); leaving it out hides
  why the turn after it behaves differently.
