---
number: 0224
title: Codex's questions, MCP forms and permission requests get cards, and "Always" is offered for an MCP tool
status: proposed
date: 2026-12-26
decided-by: Claude
affects: [docs/architecture/runners.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
## Decision

Builds on ADR 0214 and changes its last point: "Always" is offered, and other elicitations are no longer refused. What Codex sends, and when, is in
codex-facts.md, "app-server".

- **A question from the current models gets the question card** Claude's have. It isn't a request: it comes as a message with `questions`, and
  the turn goes on or waits. The answer is sent as an ordinary message: into the running turn, or as the next prompt. With several
  questions, each answer is sent with its question.
  - The question is in the file, so the card is there again after a restart. Any later message of yours closes it, so answering in the composer works too.
  - The Session needs you while the card is open. Skip closes the card and sends nothing.
- **The blocking question** (`item/tool/requestUserInput`) uses the same card and is answered by question ID. A skipped question is left out of the
  answer. "Other" shows only if Codex allows it, and a secret is typed in a hidden field. The app can't cause this request today, as it has no
  Plan mode for Codex.
- **An MCP server's form gets a card of its own**, named after the server: a text field, number field, switch, menu or list of checkboxes
  per property, with its default and limits. Accept waits for the required fields. Decline refuses. A form without fields is a yes or no.
  A form with a field the app can't draw is cancelled, and the app says so, as today.
- **An MCP server's link** shows its message and the whole address. "Open in Browser" opens it and accepts. Only `http` and `https`; nothing opens by itself.
- **More permissions** get the approval card, listing the folders and the network access asked for: Allow Once (Codex's scope is the turn), Allow for This
  Session, Deny. What the app can't put in words is shown as it came. All or nothing, no picking. The app doesn't turn on the
  feature flag this needs.
- **"Always Allow" for an MCP tool** is shown when Codex offers it. Codex writes the rule to its own config, as Claude Code does with its settings; the
  app writes nothing. The button's help says where the rule is kept, as the app can't take it back.
- **Still refused:** `account/chatgptAuthTokens/refresh`, `attestation/generate`, `applyPatchApproval`, `execCommandApproval` and the `openai/…`
  elicitations. None was seen. By their types, the first two and the forms belong to a login or capabilities the app doesn't use.

## Alternatives considered

- **Leaving the current models' questions as text,** as now: the question reads fine, but nothing says that the Session needs you while the turn waits.
- **Turning on `request_permissions_tool`:** Codex marks it as under development and warns about it in each thread. Without it Codex asks for
  each command instead.
- **Leaving "Always" out,** as ADR 0214 did: Codex's config can be edited by hand, but the same card offers it for Claude.
- **Sending an MCP form to the composer as text:** the server needs typed values, and a wrong one fails only after it's sent.
