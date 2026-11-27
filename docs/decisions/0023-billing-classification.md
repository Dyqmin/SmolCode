---
number: 0023
title: Billing-safe Strategy defaults for subscription users
status: superseded by 0027
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/product/vision.md, docs/product/requirements.md, docs/product/roadmap.md, docs/architecture/cli-facts.md]
---
## Decision

Until billing is verified, the app takes the path whose cost is known:

1. **The embedded terminal Strategy is the default for every Session.** It runs the real interactive
   `claude` (`entrypoint: cli`), which is ordinary plan usage, the same as running `claude` in Terminal.
2. **The headless Strategy (M2) is opt-in per Session.** Choosing it shows a one-line notice that `-p` usage
   may draw from a separate programmatic credit pool rather than the plan's limits.
3. **Each Session shows which path its turns ran on**, read from the transcript's `entrypoint` (`cli` vs
   `sdk-cli`), so the user can always see it.
4. **Verify before headless ships:** run comparable turns with each Strategy on a subscription and compare
   the account's usage page. If both count against the plan in the same way, a superseding ADR may drop the
   notice or change the default.

## Why

Evidence (CLI 2.1.332, see [cli-facts](../architecture/cli-facts.md)):
- The CLI distinguishes the modes. The JSONL `entrypoint` is `cli` for interactive use, `sdk-cli` for `-p`,
  and `claude-desktop` for the desktop app.
- `-p` on a subscription reported `apiKeySource: "none"` and `rate_limit_event` windows
  (`five_hour` / `seven_day` utilization), which suggests plan limits apply.
- `usage` carries a `fallback_credit` key. Per the API docs
  (platform.claude.com/docs/en/build-with-claude/fallback-credit) it belongs to a Messages API beta that
  avoids paying twice for cache writes when a refusal is retried on a fallback model. It's not a
  subscription credit pool.

Official sources (checked 2026-11-27 via an agent summary; **quote them verbatim before relying on them**):
- Support article "Use the Claude Agent SDK with your Claude plan"
  (support.claude.com/en/articles/15036540): a June 15, 2026 update says the previously announced change to
  Agent SDK usage is paused, and that "Claude Agent SDK, `claude -p`, and third-party app usage still draw
  from your subscription limits". An October 7, 2026 update adds monthly API credits to Max, Ultra and Team
  plans, which cover `claude -p` when used with an API key. The wording is ambiguous for OAuth sign-in.
- The stream-json `rate_limit_event` / `isUsingOverage` fields aren't officially documented.

So the separate-pool risk looks paused rather than gone. The policy stays until the usage-page check.

The terminal default can't cause a surprise bill. A headless default might. Milestone 1 only builds the
terminal Strategy, so this policy costs nothing now.

## Replaces / alternatives considered

- **Headless as the default**: rejected until verified; the cost to the user is unknown.
- **Assume both are billed the same**: rejected until verified.
- **Hide headless from subscription users**: rejected; native approvals and the native composer are worth
  offering with an honest notice.
