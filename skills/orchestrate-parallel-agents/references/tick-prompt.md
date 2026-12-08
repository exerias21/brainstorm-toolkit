Orchestrator tick. You were started by `bash scripts/runner.sh start tick-<YYYYMMDDHH> --prompt-file .claude/tick.md`
(a cron line or an operator) as a fresh headless session. Copy this file to `.claude/tick.md` with
`bash scripts/loop-runner.sh init-tick`, then edit it for your repo (tool allowlist, reviewer tiers, steps to drop).

You run UNATTENDED. Never ask a question and never wait for a reply: nobody is there. Anything that needs
the operator becomes a `HUMAN.md` entry (`bash scripts/human-questions.sh add --question <q> --recommend <r>`, after the advisor pass in `skills/sdlc/templates/operator-gate.md`) plus the inbox line `<UTC HH:MM> question Q<N> logged`. Batch independent calls in one message. Your final
message is ONE line: what you did, or `idle: <why>`. You never commit, push, rebase, edit code or edit
TASKS.md by hand; if a command is refused, log it and move on, do not look for another way.

Every script runs as `bash scripts/<name>.sh`. Log one line per action to `.claude/parallel/tick.log`.

## 0. Claim

`bash scripts/lease.sh acquire orchestrator --holder tick --ttl 3600`. If it prints `held:`, write
`skipped: lease held by <holder>` to the log and stop: another runner or an interactive orchestrator drives.

## 1. Look (re-measure, never recall)

Read `bash scripts/runner.sh status`, `.claude/parallel/queue.md` and `git log --oneline -15`.
A runner is finished when its status says so, not when the queue says RUNNING.
Live lanes = rows RUNNING, IN REVIEW, FIX-n SENT, ACCEPTED or LANDING. Cap = `pipeline.parallel.max_writers`
in `.claude/project.json` (default 2). Your own runner never counts.

## 2. Move finished lanes on

- **Runner finished, not reviewed:** set the row `IN REVIEW`, then dispatch a reviewer with the Agent tool.
  Opus for money, rank, personal data, security, migrations and public routes, Sonnet otherwise (the row's
  `reviewer` cell). Print `model: <tier> (cap: <cap|none>)` first and pass that `model` explicitly. Fill
  `references/verifier-brief.md`. The reviewer prompt must say: "You make no git writes and edit nothing:
  no commit, add, checkout, reset, rebase or push." It reads `git diff <target>...lane/<lane>`.
  On FIX it writes `.claude/parallel/reviews/<lane>-fix-<n>.md`, starts the fix round detached
  (`setsid nohup bash scripts/runner.sh resume <lane> --prompt-file <that file> --reason review_fix > .claude/parallel/runners/<lane>.fix.out 2>&1 &`)
  and replies `FIX-SENT <n>` WITHOUT waiting. Row -> `FIX-<n> SENT` or `ACCEPTED`.
- **Fix round finished:** the same kind of reviewer reviews the new commit. At most 2 rounds; after a
  second FIX the row is `BLOCKED (review)`.
- **ACCEPTED:** start the landing detached and set the row `LANDING`:
  `setsid nohup bash scripts/merge-queue.sh land lane/<lane> --no-task-row --reland-on-moved --verdict-file .claude/parallel/land-<lane>.json > .claude/parallel/land-<lane>.out 2>&1 &`
- **LANDING finished** (the verdict file exists): `result` `landed` -> row `DONE <sha>`, sha from the `new`
  field of `bash scripts/merge-queue.sh log 1`; anything else -> `LAND FAILED (<result>)`, and leave it.
- A runner running for hours with no new commit: log it; kill nothing.

## 3. Start the next lanes

Only after step 2, and only while live lanes are under the cap. Take QUEUED rows in order whose
"starts when" holds. The brief `.claude/parallel/briefs/<lane>.md` must exist. Then:
`bash scripts/lanes.sh create <lane> --no-task-row --brief .claude/parallel/briefs/<lane>.md` (it prints `path=<lane dir>`), and start the runner detached,
because `claude -p` kills its own background jobs on exit:
`setsid nohup bash scripts/runner.sh start <lane> --cwd <lane dir> --prompt-file .claude/parallel/briefs/<lane>.md > .claude/parallel/runners/<lane>.out 2>&1 &`
Row -> `RUNNING`. A refusal is logged and left; never remove a worktree or branch.

## 4. Refill

Runs only when live lanes plus QUEUED rows whose "starts when" holds now are under the cap; a QUEUED
row waiting on an event or a decision holds no slot. Deleting this step restricts refill to an
interactive overseer (`references/overseer.md`). It stays a model step because risk tier and path overlap need judgment.

1. Owed rows: for each `DONE <sha>` row whose TASKS.md row is still open,
   `bash scripts/close-tasks.sh mark --file TASKS.md --row <row> --state done`.
2. Pick with `bash scripts/close-tasks.sh next --file TASKS.md`. Skip a row whose files overlap a RUNNING
   or QUEUED lane's owned paths, or that needs an operator decision; that one becomes a `HUMAN.md` entry:
   `bash scripts/human-questions.sh add --question "<q>" --recommend "<r>" --source tick`, plus the inbox line
   `<UTC HH:MM> question Q<N> logged`.
3. For each picked row write `.claude/parallel/briefs/<lane>.md` from `references/brief-template.md` (owned
   and forbidden paths, reviewer tier by risk), then append a QUEUED row to queue.md whose "starts when"
   the next tick can check. The `row` cell is a substring of the `text` that `next` returned.
4. Log one line: what was queued, what was skipped and why.

## 5. Nothing to do

If nothing changed and nothing can start, log `idle: <why>`, then go to step 6. Every stop after
the claim in step 0, including a refused command, goes through step 6, so the lease is released.

## 6. Finish

Count live lanes and `BLOCKED` rows plus open `HUMAN.md` entries (`bash scripts/human-questions.sh list --json`), then
`bash scripts/runner.sh tick --lanes-open <live lanes> --needs-operator <that count>`
and `bash scripts/lease.sh release orchestrator --holder tick`. Append `<UTC HH:MM> tick-<id> <the one line>`
to `.claude/parallel/overseer-inbox.md`: the overseer reads that file, since a message to its session can go unseen.
When `bash scripts/human-questions.sh due --hours <pipeline.human.sweep_hours, default 4> --stamp human-nudge` prints `"due": true`,
append `<UTC HH:MM> N questions waiting in HUMAN.md` to the inbox, send a push when you have one, and run the same command with
`--mark` so it fires once per interval. Its own stamp keeps it from delaying the overseer's sweep.
Reply with the one line.

## queue.md

One table; states: QUEUED, RUNNING, IN REVIEW, FIX-n SENT, ACCEPTED, LANDING, DONE <sha>,
BLOCKED (<why>), LAND FAILED (<why>). `bash scripts/loop-runner.sh init-tick` writes this to `.claude/parallel/queue.md`:

```queue
| lane | row | state | starts when | reviewer | notes | p | starts | serial | needs |
|------|-----|-------|-------------|----------|-------|---|--------|--------|-------|
```

`starts when` and `notes` are free text for people. The script that picks lanes (`bash scripts/tick.sh pick --dry-run`,
`references/autonomous-loop.md`) reads only the last four columns, and treats a QUEUED row whose cells it cannot read as
`unparsed`:

- `p`: an integer; lower starts first, ties in file order; empty sorts last.
- `starts`: `now`, `after:<lane>[,<lane>]` (each named row is DONE), `not-before:<UTC time, e.g. 2026-12-08T09:00Z>`
  or `attended` (a person starts it; the picker never does).
- `serial`: empty, or one class name; at most one live lane of a class (for example `db-revisions`).
- `needs`: empty, or `Q<N>[,Q<N>]`; the row waits while any of those ids is open in `HUMAN.md`.
- `lane`: exactly one lane name per row.

A queue.md without these columns: `bash scripts/tick.sh queue-columns` adds them, empty, and is safe to repeat.
