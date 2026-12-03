---
name: sdlc-status
description: >
  Show a quick readout of the current work queue: task counts by state, the active
  task, and the most recently completed task. Also surfaces any non-terminal
  pipeline runs (so a stalled /sdlc run can't hide). Reads
  TASKS.md and .claude/pipeline/ directly — no subagents, no dashboards.
  Invoke via /sdlc-status or when the user asks "what's left?", "current task?",
  "status". Read-only by default; `--prune-stale` and `--reconcile` are opt-in, confirm-gated
  cleanup of stale/orphaned pipeline envelopes.
argument-hint: "[--prune-stale] [--reconcile] [--handoff]"
metadata:
  brainstorm-toolkit-applies-to: claude copilot codex
---

# Status — one-glance work readout

> **Toolkit paths.** Every toolkit script or template path cited here resolves, first hit wins, against: a repo-local copy installed by `setup.sh`; else the plugin root (this skill's base directory two levels up, `<base>/../..`) when it holds that path; else `~/.claude/brainstorm-toolkit/` (the global shell install).

## Flow

1. **Read `TASKS.md`** at the repo root. If missing, report "no TASKS.md yet — run `/repo-onboarding` or `/task <description>` to create one" and stop.
2. **Count checkbox states** across the file:
   - `[ ]` → pending
   - `[~]` → in progress
   - `[x]` → done
3. **Identify the active task**: the first `[~]` row, or if none, the first `[ ]` row.
4. **Identify the last completed**: the most recent `[x]` row (top of the `Done` section, or last `[x]` before it).
5. **Parse optional metadata markers** on each row (additive — absent fields are fine):
   - `_started_at: YYYY-MM-DD_`
   - `_completed_at: YYYY-MM-DD_`
   - `_blocked_reason: <short reason>_`

   Treat missing fields as **"unknown"** rather than as errors. Do not warn.
6. **Compute summaries**:
   - Cycle time per `[x]` row = `completed_at − started_at` in days, when both
     are present. Surface the median across the most recent ~10 done rows; skip
     rows where either field is unknown.
   - Blocked-reason rollup: count distinct `_blocked_reason: …_` values under
     the `Blocked` section.
7. **Scan pipeline run-state** (the discipline signal). Follow
   `skills/sdlc/templates/envelope-staleness.md` — the shared scan, including its
   false-positive guards (skip on `main_branch`, at most one report, silence when
   nothing changed). Read-only here: surface non-terminal and stale runs, don't
   rewrite them. `--prune-stale` and `--reconcile` below are the only mutating paths.

   **Quiet time (`in_progress` runs only).** For the run the scan reports, compute minutes since
   `run.json`'s `updated_at` and print `quiet <N>m`; at 30 or more add `STALLED?`. Use `updated_at`,
   never file mtime — the envelope write is the heartbeat, and mtime differs by platform. A
   `paused` run waits on a person by design, so it gets neither. `STALLED?` is separate from the
   24-hour staleness note; both can show. Same guards as the scan, nothing polls.

**Runners line.** Read `<state>/runners/*/status.json`, where `<state>` is `$PARALLEL_STATE_DIR`
when set, else `.claude/parallel` in the main worktree (what `scripts/runner.sh` uses). Each file
holds `name`, `task`, `calls`, `cost_usd`, `pending_handoff`; it carries no running/stopped flag, so
print `quiet <M>m` from the file's mtime and, when `pending_handoff` is set, `rotating`. This is how
lane work shows up with no TASKS.md row. Read-only; skip silently when the folder is absent.

**Loop line.** From `<state>/events.v1.jsonl` (the same `<state>`), take the newest `loop.tick` event
and count today's (UTC) `queue.attempt` events whose `result` is `landed`. Print the tick's age in
minutes and the count, adding `STALE?` at 180 minutes or more (the cron line may have stopped; see
`lanes.sh doctor`). Item-mode runs keep their `/sdlc` envelope inside the lane, so the Pipeline line
never shows them; this line does. Omit it when the file holds no `loop.tick`.

**`--reconcile` — backlog drift.** `TASKS.md` and the run envelopes can disagree, and
nothing surfaced it before. Run `bash scripts/close-tasks.sh reconcile --file TASKS.md`
(add `--apply` only after a single confirmation; without it the command writes nothing).
It reports drift in **both** directions — a `complete`/`completed` envelope whose matched rows
are still open (`terminal_envelope_open_rows`), an `in_progress` envelope with no TASKS.md row
referencing it at all (`inprogress_envelope_no_row`), a `[x]` row filed outside `## Done`
(`active_section_closed_row`), and a `[ ]`/`[~]` row filed under `## Done`
(`done_section_open_row`). A `_followup_` or `_manual_` row is exempt from the
terminal-envelope open-row finding — it was left open on purpose, not forgotten. A row whose
`_phase: N_` tag names a phase its own plan file has no `#### Phase N` heading for is
reported too. Print `drift_count` and one line per finding; say
`backlog: no drift` when clean. Skip silently when `scripts/close-tasks.sh` is absent
(`--no-copy-scripts` installs).

**Waves line.** Run `bash scripts/close-tasks.sh waves --file TASKS.md --gate` first. The rule it
applies: off when `pipeline.action_items.enabled` is `false` (a veto, whatever files exist), on when
`true`, and when absent on only if the file named by `pipeline.action_items.file` (default
`ACTION_ITEMS.md`) exists beside `TASKS.md` and its first line is the generated banner
(`<!-- generated — edit TASKS.md`). Read both keys first; never test the default name when `file`
is set. When it prints `enabled: true`, run
`bash scripts/close-tasks.sh waves --file TASKS.md` — read-only, no `--write`: this skill never
regenerates the file — and take `summary` and `overlaps[]` from its JSON. Skip silently when the
feature is off or `scripts/close-tasks.sh` is absent (`--no-copy-scripts` installs).
8. **Print a 3–7 line summary**:

   ```
   TASKS: N pending · M in_progress · K done · B blocked
   Active:  (P<pri>) <title> — plans/tasks/task-<N>-<slug>.md
   Last done: <title> (cycle: <D> days, or "unknown")
   Median cycle (last 10): <D> days  (omit if all unknown)
   Blocked reasons: <reason1> ×N · <reason2> ×M  (omit if no blocked rows)
   Pipeline: <slug> @ <stage> (<pipeline>, in_progress 3d, quiet 12m — reconcile)  (add STALLED? at quiet 30m+; omit if none non-terminal)
   Runners: <name> (<task or "no task">, <N> calls, quiet <M>m)  (omit if none)
   Loop: last tick <N>m ago, landed today <K>  (add STALE? at 180m+; omit if no loop.tick)
   Waves: now N across L lane(s), next M  (omit if skipped; one ⚠ line per overlap)
   ```

   If there's no active task, say "no active task — next up: <first pending>".
   A non-terminal pipeline run is the one thing worth making loud — it's how a
   skipped/abandoned pipeline becomes visible instead of lingering in JSON.

## Next step

After the summary, print **one** recommended next command with a one-line reason. Highest
match wins; stop at the first hit:

1. **Paused/failed run on this branch** → `/sdlc <input> --resume`. Read the failing
   stage's sidecar and name the class in the reason — **flaky** (a test flips across loops) ·
   **code-defect** (a consistent assertion failure) · **plan-wrong** (the failure contradicts
   a plan step) · **config-missing** (a command/env the runner needs). For a code defect,
   recommend `/task fix: <one-line failure>` first, then the resume.
2. **Non-terminal run whose work looks landed** (`base_commit` is an ancestor of HEAD) →
   `/sdlc-status --prune-stale` to reconcile.
3. **Pending sentinel** (`.claude/.next-action` non-empty) → surface each line's `cmd`
   verbatim. Never consume the sentinel here; this skill is read-only.
4. **A plan file with no pipeline run** → `/sdlc <plan>`.
5. **`[~]` in-progress TASKS.md row** → `/sdlc task-<N>`.
6. **`[ ]` pending rows** → the top one that is not tagged `_manual_` in its trailer (the
   text after the last ` — `; human-only work every dispatch path refuses — see
   `templates/TASKS.md.template`), falling through to the next pending row when it is:
   `/task` if small and bounded, `/sdlc` if it needs the full pipeline. If every remaining
   pending row is `_manual_`, say so instead of recommending a command.
7. **Nothing queued** → `/brainstorm` for ideation, or `/repo-health` for a hygiene sweep.

Print it as `Next: <command>  — <reason>`. **Recommend only; never execute.**

## `--prune-stale` (opt-in cleanup — the one write exception)

Detection alone leaves stale envelopes flagged forever. `/sdlc-status --prune-stale`
lets you actually clear them — confirm-gated, never automatic:

1. Find pipeline runs that are **non-terminal** (`in_progress`/`paused`) **and**
   either older than `discipline.staleness_hours` (default 24) **or** whose
   `base_commit` is not a real git object (`git cat-file -e <base_commit>` fails
   — a synthetic/placeholder base that nothing will ever reconcile).
2. **List them and ask for one confirmation** before touching anything: show
   each slug, stage, age, and why it qualifies.
3. On confirm, for each: if its `base_commit` is an ancestor of HEAD (work
   landed), set `run.json.status = "abandoned"` and append a one-line note; if
   it's a synthetic/garbage envelope, remove the `.claude/pipeline/<slug>/`
   directory. Report what was pruned.

## `--handoff` (refresh and print the handoff snapshot)

Run `bash scripts/handoff-state.sh`, then print the file it names (`.claude/HANDOFF.md`)
verbatim. It regenerates the file from durable state, so this is the one write `--handoff` makes,
to a gitignored file; skip every other step of this skill.

## Rules

- Pure read by default, no file writes. The exceptions are `--prune-stale`
  above, which is explicit and confirm-gated, and `--handoff`, which rewrites only the gitignored
  `.claude/HANDOFF.md`.
- No subagent calls, no multi-step workflows.
- Keep the output under 6 lines unless the user asks for detail.
- If the user wants more (e.g., "show all pending"), list them in a compact table but still no subagent.
- Missing `_started_at_` / `_completed_at_` / `_blocked_reason_` markers are
  reported as "unknown"; never raise an error or refuse to summarize.
