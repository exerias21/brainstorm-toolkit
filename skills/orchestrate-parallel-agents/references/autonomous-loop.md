# The autonomous loop: off switch, `tick.sh`, kicks

`scripts/tick.sh` is the one entry a crontab runs for the orchestrator tick. The model tick
(`references/tick-prompt.md`) is unchanged; the script puts an off switch, a lock and a failure
report around it.

```bash
bash scripts/tick.sh cron-lines          # print the hourly crontab line; installs nothing
bash scripts/tick.sh pause --reason "why"  # write the STOP file (--all: recorded in STOP as all: yes)
bash scripts/tick.sh resume              # remove it and log who resumed
bash scripts/tick.sh status [--json]     # PAUSED line first, last tick, lease holder, runners in flight
bash scripts/tick.sh run                 # one tick (cron calls this)
bash scripts/tick.sh kick                # `run` behind the hourly kick counter
bash scripts/tick.sh pick --dry-run [--json]   # what the picker would start; starts nothing
bash scripts/tick.sh queue-columns       # add the picker's columns to an existing queue.md
```

## The off switch

`pipeline.loop.stop_file` (default `.claude/parallel/STOP`) holds `by:`, `at:`, `reason:` and `all:`
lines. `pause --all` only records `all: yes` for passes other than the tick to honour; nothing else reads it yet. While it exists `run` and `kick` do nothing: no lock, no model, no runner start, exit 0, and
one `paused: <reason>` log line per hour. Runners already running finish and wait; a landing already
past its gate finishes (never stop one between its gate and its compare-and-swap). `status` prints
`PAUSED since <time> by <who>: <reason>` first, so a paused loop never looks broken or idle. The hard
off is commenting out the cron line.

## `run`

1. STOP file present: log and exit 0.
2. No tick prompt file (`pipeline.loop.tick_prompt`, default `.claude/tick.md`; `loop-runner.sh
   init-tick` writes one), or neither `pipeline.loop.tick_allowed_tools` nor
   `pipeline.parallel.runner.allowed_tools` set: log `tick not-configured: <what>`, exit 0. This is
   not a failure and adds no HUMAN.md item.
3. Take `.claude/parallel/tick.lock.d` (a mkdir lock holding the pid). A live holder makes the run a
   no-op; a dead holder's lock is reaped and logged.
4. Run the picker as a dry run (see below) and note which lanes are RUNNING.
5. Run `runner.sh start tick-<UTC time>` in the foreground, so the lock spans the tick, with
   the model from `pipeline.loop.tick_model` (default `sonnet`), `--max-turns` from
   `pipeline.loop.tick_max_turns` (default 80) and the allowlist above. The prompt takes the
   `orchestrator` lease itself.
6. Append the shadow-log line.

One line per run goes to `.claude/parallel/tick.log`: `<UTC> tick <ran|paused|busy|failed|not-configured> ...`.
A model tick that exits non-zero is logged (`exit=3` means permission denials) and adds no HUMAN.md
item. A failure in the script's own steps adds one, `tick failed: <step> exit <rc>`, through
`human-questions.sh add --source tick`.

## Kicks

When a lane or fix-round runner (`start`, `resume`, `rotate`, never a `tick-*` runner) exits,
`runner.sh` starts `tick.sh kick` detached, so a ten-minute lane lands in minutes instead of at the next
hour. It never changes the runner's exit code or verdict. A kick is a no-op unless the repo's cron already
has run `tick.sh run` (`.claude/parallel/tick.enabled` exists) and the tick prompt file exists. Only a `run` that passed the STOP and not-configured checks writes `tick.enabled`; `pause`, `resume`, `status` and `kick` never do, and a kick in a repo without it touches no file, not even the log. It checks the
STOP file and the tick lock before it counts, so a lane that exits during a running tick does not use up
quota. `pipeline.loop.kicks_per_hour` (default 4; 0 turns kicks off) caps it per UTC hour; past the cap
the log says `kick skipped: cap N/h`.

## Guardrails

Each is cheap, deterministic and in a script, so it holds when the model forgets.

- **Refuse before the gate.** `merge-queue.sh` refuses a landing whose target folder holds an
  `index.lock` (`refused-target-busy`, exit 6) before the rebase and the gate. After the gate a lock
  that clears is retried at the checkout update (3 tries, 5 seconds apart); the gate never reruns.
- **One automatic re-land.** The tick prompt lands with `--reland-on-moved`: when the target moved
  during the gate the queue rebases and tests once more without a model. A second move, a conflict or
  a red gate is an attention item, not a retry.
- **A gate that cannot hang the queue.** `pipeline.parallel.gate_timeout_s` (default 0, no limit)
  kills the gate's process group and ends it as `tests-timeout` (exit 4, counted with
  `tests-failed`). Size it at about 1.5 times the 95th-percentile gate time in `merge-queue.jsonl`
  and re-check it monthly; the queue's lease is held for at least that plus 600 seconds.
- **Stale locks.** `tick.sh run` runs `lanes.sh sweep-locks` before the model tick, and
  `loop-runner.sh`'s debris sweep calls it too. With `/proc` a lock goes only when it is empty, over
  60 seconds old and no `git` process has its working directory in that worktree; elsewhere the
  older rule (over 10 minutes, no git running at all) applies. `pipeline.loop.lock_reaper` false
  turns both off. `lanes.sh sweep-locks --dry-run` shows what it would remove.

## The picker (dry run)

`tick.sh pick --dry-run` reads `queue.md` and says which QUEUED rows it would start now and why it
would not start the others. It starts nothing, writes nothing, runs no model and always exits 0 when it
could read its inputs (1 when `human-questions.sh list` or `lanes.sh list` failed). Without `--dry-run`
it exits 2: this release only measures it.

Rows are taken in `p` order, then file order. A row is skipped with the first reason that applies:

| Reason | Meaning |
|---|---|
| `unparsed` | the table has no `p`, `starts`, `serial`, `needs` columns, or a cell of the row does not follow the grammar in `references/tick-prompt.md` (including a `lane` cell naming two lanes) |
| `waiting:<starts cell>` | `after:` names a row that is not DONE, `not-before:` is in the future, or the cell is `attended` |
| `needs:Q<N>` | that id is still open in `HUMAN.md` |
| `no-brief` | there is no brief file for the lane |
| `no-owned-paths` | the brief has no globs under `## You own` |
| `overlap:<lane>` | an owned glob overlaps one of a live lane's, or of a lane this pass would already start |
| `cap` | live lanes plus lanes this pass would start are at `pipeline.parallel.max_writers` (default 2) |
| `serial:<class>` | a live lane, or one this pass would start, has the same `serial` class |

How it reads the files:

- **Live lanes** are the queue rows in state RUNNING, IN REVIEW, FIX-n SENT, ACCEPTED or LANDING, plus
  any lane `lanes.sh list` shows that has no queue row at all. A lane whose row says DONE, BLOCKED or
  LAND FAILED is not live.
- **Brief file:** the `lane` cell names it: `.claude/parallel/briefs/<lane>.md` (the same file
  `tick-prompt.md` step 3 passes to `lanes.sh create --brief` and `runner.sh start --prompt-file`).
- **Owned paths** come from that brief's `## You own` section, the same list a worker reads: one glob
  per `- ` line, the first backticked span or else the first word. A line that starts with `<` is
  a placeholder and is ignored. A live lane with no brief owns nothing the picker can see.
- **Overlap** is conservative: two literal paths overlap when they are equal or one is inside the
  other; if either side has a wildcard, they overlap when one matches the other or their literal
  prefixes nest.
- **Open questions** are the `id` fields of `human-questions.sh list --json` for `HUMAN.md`.
- Cells are read with a trailing carriage return stripped, so a queue.md saved with Windows line
  endings reads the same.

`--json` prints one line, `{"started": [<lane>...], "skipped": [{"lane", "reason"}...], "live": [<lane>...], "cap": N}`;
`started` means "would start". Without it the same facts print as `would start:`, one `skip <lane>: <reason>` per row
and `live:`.

`tick.sh queue-columns` appends `p | starts | serial | needs`, empty, after the last column of every queue table
(keeping `starts when` and `notes` as they are), leaves a table that has them untouched and prints `unchanged`.
Run it once on a queue.md that predates the picker. `loop-runner.sh init-tick` writes a new queue with the columns.

### The shadow log

`tick.sh run` runs `pick --dry-run --json` just before the model tick and, after it, appends one line to
`.claude/parallel/pick-shadow.log`:

```
2026-12-08T10:00:21Z would-start=lane-a,lane-b moved=lane-a agree=no
```

`would-start` is what the picker chose, `moved` is the lanes whose queue row the model changed to RUNNING
during that tick (`-` for none), and `agree=yes` means the two sets are equal. A picker that failed writes
`pick-error=rc<N>` and `agree=no`, and the first line of its error goes to the tick log; the tick runs
regardless.

To read a measured week: `grep -c agree=yes` against `grep -c agree=no` gives the rate. For each `no`, check the
row in `queue.md` and the same hour's `pick` output (`tick.sh pick --dry-run`): a lane in `would-start` but not
`moved` is a row the model held back (look for a judgement the picker lacks); a lane in `moved` but not
`would-start` is one the picker would have refused (read its skip reason). Lines with `would-start=-
moved=-` are idle ticks. A table without the new columns makes every line `no` for a QUEUED row, so run
`queue-columns` before the week starts.

## Related config

`pipeline.loop.lock_reaper` (default `true`) lets the loop remove a stale git `index.lock`;
`pipeline.parallel.gate_timeout_s` (default 0, no limit) bounds the merge queue's gate. Both are
documented in `docs/CONFIG.md`.
