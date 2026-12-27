---
number: 0236
title: A proposed plan is answered the harness's own way, as a decision or as the next message, and nothing is written unasked while it plans
status: proposed
date: 2026-12-27
decided-by: Claude
affects: [docs/architecture/runners.md, docs/architecture/commands.md, docs/architecture/codex-facts.md, docs/architecture/adding-a-harness.md, docs/product/glossary.md]
---
## Context

ADR 0072 has a plan as a request that waits: accepting, revising and rejecting are decisions on Claude Code's `ExitPlanMode`. Codex sends none. Its turn ends
with the plan, and its plan mode is only instructions: the sandbox stays as it was, and a write went through unasked (codex-facts, "Plan mode").

## Decision

- **A plan is a thing of its own** (`ProposedPlan`), not a request. It comes from a request that waits, or from a turn that ended (`RunnerEvent.planProposed`).
  The card and the Plan view are the same.
- **The driver carries the answer out** (`HarnessPlanMode.answer`), and says which modes a plan can be accepted into. It returns the next message, if that's how the
  agent hears of it. No request is made up for a harness that sends none.
- **A plan that nothing waits for stays until the user answers or writes something else,** as an unanswered question does: also when they look at another Session or
  the idle process is stopped. The Session needs the user meanwhile. If the answer can't go out, the plan is there again.
- **While it plans, a harness may not write unasked.** Where its plan mode doesn't see to that, the app does: Codex plans in a read-only sandbox, and asks for
  more. From Bypass too, which is how the plan is carried out, not how it's made.
- **Accept goes on in the mode the Session had.** Claude Code goes to Manual, as its CLI does.
- **A message that needs the other mode waits for a turn of its own** if the harness can't change a running one. Joined to the running turn, what should be
  planned would be done.
- **Plan mode is the Session's own.** A new Session, a fork and a side chat start without it. A nested Session of a planning one plans too: it may be no looser than its
  parent (ADR 0205).
- **After a restart the plan is there again once the Session is opened,** read from its transcript: the Session still plans, its last turn ended with a plan, and no
  other began. The app keeps no copy, so a plan answered elsewhere goes away by itself. Only a rejection is kept (the plan's ID), as Codex isn't told of one. Nothing
  starts until the answer. Until it's opened the sidebar doesn't know of the plan. Claude Code's request ends with its process, so its plan doesn't come back.

## Alternatives considered

- **A made-up request for Codex:** less to change, but every place that answers a request would have to know that nobody waits for this one.
- **Codex's plan mode as it is, with write access:** the model kept to its instructions when tried, but "plan before changing anything" would rest on that alone.
- **No card after a restart** (the first version): the Session was still in plan mode, and nothing said that a plan waited.
- **Marking the Session in the sidebar right after launch:** the index would have to know of plans. It can come later.
