# Overseer hardening: the toolkit side

## Direction

A review of 36 hours of an unattended cron tick plus an interactive overseer in a consumer repo
(2026-12-02 to 2026-12-04) found a healthy tick and a stalled overseer. All 39 ticks exited 0 and
23 lanes started, 19 of them landed. Lanes still sat idle for about 10 hours, because:

- two open question dialogs (9.5 h and 3.5 h) hid 9 to 11 tick messages, one of them a `BLOCKED`;
- only the overseer could refill, and the refill cap counted QUEUED rows that could not start;
- standing permissions (push, keep the queue going) lived only in chat, so they were asked again;
- about 17 TASKS.md rows stayed open after their lanes landed, because the repo's queue had no
  `row` column;
- `close-tasks.sh` could not see or mark the repo's 316 open rows under `## Roadmap 2026-10-03`;
- 23% of ticks were idle and each still loaded a full session, and hourly-only ticks turned a
  10-minute lane into a 3-hour one.

Repo-side fixes go to the consumer's overseer as a brief. This plan covers what the toolkit ships.

### Conventions & reuse

- `close-tasks.sh`: one Python core, subcommands dispatched in `main()`; `open_kind()` is the
  single section rule; `undone_rows()`, `row_slugs()`, `ref_rows()`, `plan_file_for()` and
  `loop_failure_counts()` are reused by the new subcommand. bdt runs the script live: edit a copy,
  swap it in with `mv`.
- Agents: `agents/question-advisor.md` is the shape (read-only `tools:`, JSON output, named at a
  real dispatch site).
- Reference files load on demand from a one-line pointer in the skill; the orchestrate skill body
  is at the 18000-byte budget.
- Gotchas: a `references/` path from another skill dangles on Copilot and Codex installs; name
  the skill instead.

### Implementation Steps

#### Phase 1 — Overseer contract, section rule, candidates, advisor (0.23.0)

1. **Section rule.** `pipeline.tasks.open_sections` (heading substrings) makes `mark`, `tag` and
   the new `candidates` accept unchecked rows under those headings; `next`, `waves` and `add` stay
   on Active / Pending. With no match, a row found under another heading returns code
   `not_open_section` with the heading and the key to set. Effort: S.
   Files: `scripts/close-tasks.sh`, `templates/project.json.example`, `docs/CONFIG.md`.
   Proof: `test-hooks.sh` case "close-tasks open_sections" (would catch `next` taking a Roadmap
   row, or `add` writing under it).
2. **`close-tasks.sh candidates`.** Read-only. Filters (`_manual_`, behind an open `_after:`,
   queued in a queue.md `row` cell, at the failure cap) with counts per reason, annotates each
   row (section, priority, plan, phase, files, bug, slug), never ranks; `--limit` (default 40).
   Effort: S. Files: `scripts/close-tasks.sh`. Proof: `test-hooks.sh` case "close-tasks
   candidates" (would catch a silent drop or a limit that cuts the total).
3. **`agents/next-work-advisor.md`.** Read, Grep and Glob only; at most 5 picks with why now,
   unblocks, risk, size, conflicts with live lanes; copies the row text exactly so it works as a
   `--row` needle. `models.next_work_advisor`, Sonnet by default. Effort: S.
   Files: `agents/next-work-advisor.md`, `.claude-plugin/marketplace.json`,
   `skills/sdlc/templates/models.md`, `templates/project.json.example`, `docs/CONFIG.md`.
4. **`references/overseer.md`.** The inbox file and cursor, no question dialogs while lanes are
   live, standing grants in the decision log, the startable-row cap and briefed backlog, the
   `row` column and owed-row sweep, the what-next procedure (`candidates`, advisor,
   `next-up.md`, `reply "go 1,2,4"`), session size and rotation, and what the tick driver should
   do. One pointer in the orchestrate skill's section 12. Effort: S.
5. **Tick prompt.** The refill cap counts only startable QUEUED rows; step 6 appends the one-line
   result to `.claude/parallel/overseer-inbox.md`. Effort: S.
   Files: `skills/orchestrate-parallel-agents/references/tick-prompt.md`.

#### Phase 2 — Driver: skip idle ticks, tick on events

6. **Fingerprint skip.** `runner.sh tick --if-changed` (or the cron line `loop-runner.sh` writes)
   hashes queue.md, `runner.sh status`, HEAD and the inbox length, and exits before starting the
   model when the hash matches the last tick's, logging `idle: unchanged`. Effort: S.
   Proof: a `test-parallel.sh` case where an unchanged repo starts no fake `claude`.
7. **Event ticks.** When a managed runner, fix round or landing exits, start one tick under the
   same lock; cron stays the hourly fallback. Effort: M. Proof: a fake runner exit starts exactly
   one tick, and two exits within a second start one.
8. **Inbox from `loop-runner.sh --lane`.** Its overseer line (`pipeline.loop.overseer`) also goes
   to the inbox file. Effort: S.
9. **Overseer rotation keeps its name.** A fresh overseer session easily starts unnamed, and then
   messages addressed to it by name miss it. `/session-handoff --overseer` runs
   `handoff-state.sh overseer-mark` once the note exists. That writes
   `.claude/parallel/overseer-handoff.pending` (JSON, UTF-8, LF: note path repo-relative, name,
   time). The name is `pipeline.loop.overseer`, for example `orch-overseer`; when it is empty the
   marker has no name and the hand-off prints only the bare-`/clear` advice. The hand-off then
   says: run a bare `/clear` here, which keeps the name, or close this session and start
   `claude -n <name> "<prompt>"`. On Copilot and Codex, `--overseer` writes the marker and prints
   the hand-off only (no SessionStart hook, no `claude -n` there). A second `SessionStart` entry
   (`startup|clear`, Claude only) runs a new thin `scripts/hooks/overseer-handoff.sh`, with no
   arguments in the command: `sync-global.sh` matches hook commands by script basename at end of
   line, so an argument would break its dedup and uninstall. With no marker it exits after one
   file test, before any interpreter probe or stdin read. Otherwise, a `session_title` equal to the
   name gets `additionalContext`: read the note, then the inbox from the cursor, then run
   `overseer-claim`, which deletes the marker. An absent title gets only a `systemMessage` rename
   hint (no model tokens). Any other title, a marker older than 24 h (its JSON time) or a missing
   note gets nothing. The hook never deletes the marker and never touches the plain reseed's
   state. `handoff-state.sh` gains subcommand dispatch: `overseer-mark` and `overseer-claim`; no
   subcommand keeps today's HANDOFF.md behaviour. Effort: S.
   Files: `scripts/hooks/overseer-handoff.sh` (new), `hooks/hooks.json` (entry and description),
   `setup.sh` (second entry in both the merge-helper and jq paths), `scripts/handoff-state.sh`,
   `skills/session-handoff/SKILL.md` (argument-hint), `references/overseer.md`,
   `templates/project.json.example` and `docs/CONFIG.md` (`pipeline.loop.overseer` also names
   the overseer session), `README.md`, `docs/LOOP-HYGIENE.md`, `docs/SEAM.md`.
   Proof: `test-hooks.sh` cases: no marker runs no interpreter, a matching title gets the pointer,
   no title gets the hint only, another title stays silent, a stale marker and a missing note stay
   silent, the hook never deletes the marker, mark then claim round-trips, and an empty name marks
   without one; `setup-roundtrip.sh` still passes with the second entry.

#### Phase 3 — Factory scorecard and breakers

10. **Scorecard.** One JSONL line per tick and per landing in `.claude/parallel/scorecard.jsonl`:
    queue-to-landed time, first-time landing rate, fix rounds, cost per landed row, idle ticks.
    `runner.sh report --scorecard` sums a day. Effort: M.
11. **Circuit breakers.** `pipeline.parallel.daily_cost_cap` and `max_failed_landings` (default
    3 in 24 h): when either trips, the tick starts nothing, logs why and writes an inbox line.
    Effort: M.
12. **Failed-landing triage.** `merge-queue.sh` names the failure kind in the verdict
    (`target_moved`, `test_failed`, `conflict`, `flaky` when a re-run passes), so "target moved"
    stops reading as a test failure. Effort: M.

### Cross-Module Touchpoints

- `/session-handoff` is the rotation path the overseer contract names; step 9 adds `--overseer`
  (writes the hand-off marker and prints the rotation that keeps the session name).
- `operator-gate.md` and `question-advisor` stay the triage pass before any operator question.

### Open Questions

- Should `candidates` also drop rows whose plan files overlap a live lane's owned paths? Today it
  leaves that to the advisor, since owned paths live in briefs, not in a file the script reads.
- Holdout acceptance checks (tests the coding lane cannot edit) are left out until the scorecard
  shows how often a lane edits its own tests.
- Step 9: does SessionStart input carry `session_title` when `source` is `clear`? The docs do not
  say. Check once with a scratch hook that logs stdin; if absent, treat a marker plus the
  configured name as a match on the clear leg.
- Step 9: reuse `pipeline.loop.overseer` as the overseer's session name (recommended; widen its
  CONFIG.md comment) rather than add a second key that would drift.
