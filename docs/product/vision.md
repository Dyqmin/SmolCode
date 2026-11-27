# Vision

## The problem

The official Claude Code desktop app keeps a `claude` process alive for every session (100–250 MB each)
until the user explicitly archives it. You can't even *view* a session without a running process. Ten open
sessions can cost gigabytes of memory, and most of them are only being read.

## What we build

A native macOS app, written in Swift, that wraps the real `claude` CLI. It's a lighter alternative to the
official desktop app. It reads the transcripts Claude Code already writes and runs `claude` only while a
Session is actually being worked on. Working name: `AppName` (placeholder; see CLAUDE.md for renaming).

## Who it's for

Developers on a **Claude subscription** who run several Claude Code Sessions across several repos at once,
and who keep losing track of which Session needs them and what happened while they were away. They
like native Mac apps and notice when an app burns memory or attention. API-key users are out of scope for
now (ADR 0026).

## Core principles (non-negotiable)

1. **Viewing spawns zero processes.** Browsing any number of Sessions, transcripts and Workspaces starts no
   `claude` process. A process exists only while a Session is actively being run. (ADR 0003)
2. **The JSONL transcript is the Read model.** Claude Code writes every Session to
   `~/.claude/projects/<encoded-cwd>/<session-id>.jsonl`. The app reads it and **never writes to it**, or to
   anything else under `~/.claude`. (ADR 0002)
3. **Unidirectional data flow.** State flows down from the JSONL; intents flow up to the process (prompt on
   stdin, keystrokes into the PTY, approval responses, SIGINT). It is not two-way binding. (ADR 0005)
4. **Attention-first UI.** The scarce resource is the user's attention and their ability to resume a task.
   (ADR 0016, 0017)
5. **Native and calm.** System components, one shared spring, no attention-seeking motion. (ADR 0018)
6. **No rewrites later.** Anything we expect to make extensible later (Layouts, commands, Strategies) is
   designed as a registry or as data from day one, even if only built-ins exist at first. (ADR 0013, 0014)

## Non-goals

- Replacing the CLI. We wrap the real `claude`; we don't reimplement the agent.
- Parsing terminal output. (ADR 0009)
- The features listed as "later" in the [roadmap](roadmap.md): task queue, worktrees, automations, and so on.
  (ADR 0021)

## Billing caveat

In 2026 Anthropic announced that `claude -p`, the Agent SDK and third-party apps would draw from a separate
pool, then paused that change: per the support article, they "still draw from your subscription limits".
This could change again. The app's main mode is headless (`claude -p` behind the native composer, ADR 0027). Each
Session shows which billing path it ran on, and one setting switches every Session to the terminal Strategy
if billing changes (evidence in ADR 0023 and [cli-facts](../architecture/cli-facts.md)).
