---
name: session-handoff
description: >
  Write a hand-off for a working session (usually an orchestrator) about to be cleared, so a
  fresh session can pick up without the transcript: what landed, what is in flight, what waits
  on the human, what to do first. Every claim is re-measured from durable state (git, TASKS.md,
  lanes, runners, leases, envelopes), not recalled. Use when the user says "write a handoff",
  "I'm clearing this session", "hand this off", "/session-handoff", "wrap up for the next
  session", or before a long session ends.
argument-hint: "[--review] [--overseer] [--out <path>]"
metadata:
  brainstorm-toolkit-applies-to: claude copilot codex
---

# Session hand-off

> **Toolkit paths.** Every toolkit script or template path cited here resolves, first hit wins, against: a repo-local copy installed by `setup.sh`; else the plugin root (this skill's base directory two levels up, `<base>/../..`) when it holds that path; else `~/.claude/brainstorm-toolkit/` (the global shell install).

A hand-off is read by a session that knows nothing. It over-trusts whatever it reads, so the
note's job is to be **true, short and actionable**. A transcript summary is none of those: it
is written from memory, it keeps the story and drops the state.

## 1. Measure, do not recall

**Run `bash scripts/handoff-state.sh` first.** It rewrites `.claude/HANDOFF.md` (at most 60 lines)
from durable state: branch and last commits, in-progress runs and how long each has been quiet,
open lanes, TASKS counts and `[~]` rows, the newest decisions, the pending next-action, and a
paste-ready prompt. Read the file it prints; do not rebuild any of that by hand. Hooks keep it
current, but the script is the only way to be sure it is current now.

Then measure only what the snapshot does not hold, in one batch, skipping any source the repo
lacks:

| Source | Command | Gives |
|---|---|---|
| Unpushed | `git log --oneline @{u}..HEAD` | what still needs a push (and whose it is) |
| Dirty tree | `git status --short` | uncommitted work; name each file and whose it is |
| Runners | `bash scripts/runner.sh report` | calls, cost, denials per runner and per task |
| Leases | `bash scripts/lease.sh list` | anything still held |
| Background jobs | the session's running background tasks; cron jobs the session armed | what will still fire after the clear |
| Human decisions | `HUMAN.md`: `bash scripts/human-questions.sh list` | still open |

Anything you cannot measure, mark **unverified** rather than dropping or asserting it.

## 1b. Reconcile with TASKS.md

Before writing the note, list every in-flight item and every queued next step, and check each
against `TASKS.md`. For one with no matching open row, append it with
`bash scripts/close-tasks.sh add --file TASKS.md --text "<item>" --unless "<needle>"`
(`--state active` for in-flight, the default open for queued). Never tick, close or rewrite an
existing row; a note that holds the only record of a step dies with the session. Skip when
`TASKS.md` or the script is absent. The note then cites each step by its row instead of restating
it, and reports `rows added: N`.

## 2. Add what the snapshot cannot know

`HANDOFF.md` is regenerated, so never write into it. Put session knowledge in
`.claude/handoffs/<YYYY-MM-DD>-<slug>.md` (create the folder; `--out` overrides): **at most 10
lines**, each a fact with provenance (a sha, a command and its result, a `path:line`, a run id).
Only what durable state cannot show:

- what is waiting on the human, with your recommendation, labelled as one;
- how work was driven, if the recipe is not obvious from the repo;
- a rule that bit this session and will bite again (a refused command shape, a race).

Rules:

- **Uncommitted work is named file by file**, with whose it is. Commit your own first if you
  can; never commit another session's work to make the note tidier.
- **Denials are copied verbatim** and marked escalated or not. The next session must not retry
  a denied action by another route.
- A decision made or a pitfall found goes to `DECISIONS.md` or `GOTCHAS.md`, not into the note.
- No secrets, credentials, connection strings or personal data, even when the repo is private.

## 3. `--review`: how the session's way of working went

When asked (or when the session changed how work is driven), add a short section comparing
this session's driver with the previous one, from measurements, not impressions:

- **Throughput:** items landed, landings refused and why (tests, conflicts, target moved).
- **Cost:** `runner.sh report` totals; the most expensive runners and what made them so
  (re-tries, oversized prompts, fix-up rounds).
- **Friction:** denials by cause (command shape, allowlist pattern, hook), silent failures,
  races, load-related test failures; which were fixed and which still bite.
- **Keep / change:** two or three concrete changes for the next session, each tied to a
  measured cause.

## 3b. `--overseer`: rotate the overseer without losing its name

When the session being cleared is the overseer, after the note is written run
`bash scripts/handoff-state.sh overseer-mark --note <path>`. It records the note and the name from
`pipeline.loop.overseer`; stop and report if it exits non-zero. Then print the rotation advice:

- run a bare `/clear` in this session: it keeps the session name, and the SessionStart hook points
  the fresh context at the note; or
- close this session and start `claude -n <name> "<paste-ready prompt>"`, with the name the marker
  holds (skip this option when the name is empty).

On Copilot and Codex there is no such hook and no `claude -n`: print the hand-off only.

## 4. Before you finish

- Re-read the note as the next session would: every path exists? Every sha is on the branch it names?
- Tell the user where `.claude/HANDOFF.md` and the note are, and the one decision still waiting on them.
- **End the reply with the paste-ready block.** Read `references/prompt-template.md` now and print
  the prompt from the end of `HANDOFF.md`, adding the note's path and its waiting-on-human line.
