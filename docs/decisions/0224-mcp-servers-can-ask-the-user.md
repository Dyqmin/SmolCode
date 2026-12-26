---
number: 0224
title: An MCP server can ask the user, with a form or a link, and "Always Allow" is offered whichever harness keeps the rule
status: proposed
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
## Decision

Changes the last point of ADR 0214, which left "Always" out and refused every elicitation that isn't a tool call. The cards belong to no harness: a Runner
that gets such a request fills an `MCPForm`.

- **A form gets a card named after the server,** with a control per property (text, number, switch, menu, checkboxes) that starts with the server's
  default. Accept waits until the server's limits are met. Decline refuses.
- **A form with something the card can't show is cancelled as a whole,** and the user is told. A field left out unseen would be a wrong answer.
- **A link shows its whole address.** "Open in Browser" opens it and accepts. Only `http` and `https`, and nothing opens by itself.
- **"Always Allow" is shown when the harness offers it** and keeps the rule itself, as Claude Code already did. The app writes nothing to a harness's
  config (ADR 0213). The button's help says where the rule is, as the app can't take it back.

## Alternatives considered

- **Leaving "Always" out,** as before: the same card offers it for Claude, so its absence would need explaining.
- **Asking for the form's values in the composer:** the server needs typed values, and a wrong one fails only after it's sent.
