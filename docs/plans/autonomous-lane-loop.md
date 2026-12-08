## Brainstorm Result: An autonomous lane loop (a deterministic cron tick drives; a manager refills; a liaison talks; a planner plans)

Written 2026-12-07 from one adopter's measured two-week run of the parallel-agent flow
(`skills/orchestrate-parallel-agents/`, its `references/tick-prompt.md` and `references/overseer.md`)
and that operator's rulings on what to change. The toolkit was read at `88dff68` (v0.23.0). Every
`path:line` below is relative to the toolkit root and is at that commit. Nothing in the toolkit was
edited to write this.

The adopter is called **"the adopter"** throughout. Its numbers are quoted; its names, paths and data
are not. Where a number comes from a short sample it says so.

### Direction

Today the toolkit's unattended flow has two drivers: a cron **tick** that is a full model session
(`references/tick-prompt.md`: claim, look, review, start lanes, refill the queue, report) and an
interactive **overseer** session above it (`references/overseer.md`: inbox, question sweeps, refill,
hand-offs). In the adopter's run the lane layer under them worked, and the two driver layers were
where it fell over.

This plan replaces both drivers with four parts that each have one job:

| Part | Runs as | Does | Never does |
|---|---|---|---|
| **Tick** | cron, every hour (plus a kick when a lane, fix round or landing exits) | checks the STOP file, takes the lock, reaps stale locks, runs the **picker script** (no model) to start lanes, then calls a model **only** if a lane needs a review, a verdict needs acting on, or a landing failed | plan, refill, write briefs, talk to the operator |
| **Manager** | headless model run, a few times a day | writes `today.md` (the daily work list) from the task list and plans, writes briefs for the Ready rows, flags stuck runs and "plans running dry" | start, review or land lanes |
| **Liaison** | a custom agent the operator talks to (terminal or phone) | status, phone pushes when the push channel is live, asks the open `HUMAN.md` items through the question advisor, records answers | plan, brainstorm, start or land anything, edit code |
| **Planner** | an interactive session the operator opens when wanted | `/brainstorm`, plan files, task rows, decisions | drive lanes, hold the orchestrator lease, commit while a landing runs |

The model is used for the work (runners), for reviews and for landing judgement. It is not used to
decide what to start: that is a script reading a file.

### How this fits what exists

| Exists today | Fate | Why |
|---|---|---|
| `scripts/runner.sh`, `scripts/lanes.sh`, `scripts/lease.sh`, `scripts/merge-queue.sh` | **kept**, small changes to `merge-queue.sh` (guardrails G1, G3, G6) | the measured gain came from this layer |
| `scripts/close-tasks.sh` (`candidates`, `next`, `waves`, `mark`) | **kept**; the manager calls `candidates` / `waves`, the tick calls `mark` at DONE | one parser for TASKS.md, already tested |
| `agents/next-work-advisor.md`, `agents/question-advisor.md` | **kept**; the manager uses the first, the liaison the second | |
| `references/verifier-brief.md`, `references/brief-template.md` | **kept**; the brief template gains a "registries this repo pins" slot (G7) | |
| `scripts/human-questions.sh` | **extended** with typed attention-item fields and ask-once stamps (part c) | today it holds `question`, `recommend`, `context`, `source` only |
| `references/tick-prompt.md` | **cut down**: step 2 (move finished lanes on) stays a model step; steps 3 (start) and 4 (refill) leave the model; step 0's claim and step 6's report move into the script | steps 3 and 4 are the "model decides what to start" the operator ruled out |
| `references/overseer.md` | **retired**. §1 question sweep → liaison; §3 standing grants → read by the tick prompt and the liaison; §4-§5 keep-the-queue-fed and what-to-queue-next → manager; §6 keep-small and hand-off ritual → deleted; §7 tick driver → becomes the picker spec here | the overseer was the bottleneck in both measured runs (its own header records a 10-hour idle; the adopter recorded 27 hours) |
| `scripts/loop-runner.sh --lane` (`scripts/loop-runner.sh:22-28`) | **kept** as the "no queue file" variant: it already picks a TASKS row by code (`close-tasks.sh next`) and holds the `orchestrator` lease. The new tick is its multi-lane, queue-file sibling and shares the lease, so the two never run together | |
| `scripts/handoff-state.sh overseer-mark/overseer-claim`, `pipeline.loop.overseer`, `.claude/parallel/overseer-inbox.md` + `.cursor` | **deleted** after the migration (step 6) | one driver needs no inbox and no overseer hand-off |

`SKILL.md` is 18,680 bytes against an 18,000-byte body budget (`scripts/ci/check_contracts.py:1453`,
frontmatter not counted). Every SKILL.md edit here must be byte-neutral or negative: the new material
lives in `references/` (a new `references/autonomous-loop.md` replaces `references/overseer.md`, and the
§12 pointer at `SKILL.md:263` is retargeted).

### 1. The problem, measured

Generic phrasing first, the adopter's numbers after each.

1. **The driver that decides what to start was a model, and it was also the one that stalled.** When
   no row could start, nothing changed until a person came back. Adopter: 27 consecutive hours of
   idle ticks while four rows sat BLOCKED on "needs an interactive session" and the interactive
   overseer, which was live, waited for the operator. 72 model ticks in 5 days used about 3 hours of
   model time; 18 were idle and still loaded a model; 5 in a row wrote the same idle line. Tick cost
   per call was never recorded.
2. **Two drivers on one queue fight.** Adopter: 4 ticks skipped because the interactive session held
   the queue claim; target-branch moves during a landing were caused by the interactive session
   committing; tick-to-overseer messages were "not reachable".
3. **The interactive driver is mostly bookkeeping.** Adopter: 70-83% of the interactive driver's tool
   calls were git, lock, queue, hand-off and board chores (upper bound, broad pattern; 15 sessions,
   about 4,700 calls). A thin-orchestrator rewrite cut calls per session but raised the bookkeeping
   share. 19 hand-off files in about three weeks; a new driver session every 14 hours on average.
4. **The operator still had to ask.** Adopter: about one "what's next / status" message a day, and the
   operator asked four times for the process to run itself.
5. **Runners were denied read-only checks.** Adopter: 84 denials over 176 runner calls (48%), 4 hard
   stops; in one week 17 of 28 denials were read-only inspection and 5 were syntax checks
   (`bash -n`, `shellcheck`, a compose `config`). 15 of 18 lane results left a check "for the
   orchestrator to run".
6. **Landings wasted whole gates.** Adopter, 142 merge attempts: 89 landed, 18 tests-failed,
   12 refused-target-worktree, 4 target-moved. Refusals arrived after the gate had run for
   1,080-1,475 s. Worst gate about 1,630 s; 6-7 hours of serial gate time on busy days. In one week
   all 8 tests-failed attempts were **deterministic** registry misses (a new relation or module not
   added to a ratchet list), each failing twice; none was a flake.
7. **Locks in lane worktrees were never cleared.** Adopter: 3 lanes blocked 21-34 hours each on an
   empty, stale `index.lock` in the lane's worktree; only the main index had a clearer.
8. **The driver code itself churned.** Adopter: about 4,870 lines exist only to run the process; 46% of
   all process-code additions since October landed in the last 14 days; the tick script and prompt
   were edited every day they existed.

**What worked, and must survive.** Worktree lanes plus the serial merge queue: the adopter's commits
per day went from 9.8 to 27.4 when lanes arrived, with the process share of commits falling from 22%
to 10%. Lane landings: 9.2 a day on average with lanes and no tick (14.3 a day in the best week, with
the operator actively driving), 12.0 a day in the 3-day hourly-tick era (nights included: 14 lands a
day on three days running), 6.0 a day in the 3-day overseer era (a weekend in it). The 3-day samples
are short; do not read more into them than "the tick landed work at night; the overseer did not beat
it".

### 2. Outside sources

- Anthropic, "Building effective agents" (2024-12-19), https://www.anthropic.com/engineering/building-effective-agents :
  use the simplest thing that works; add complexity only when it measurably helps.
- Anthropic, "Harness design for long-running apps" (2026-03-24), https://www.anthropic.com/engineering/harness-design-long-running-apps :
  remove one harness part at a time and measure; an all-at-once simplification failed; the separate
  skeptical evaluator was load-bearing. Basis for the stepwise migration in §5 and for keeping reviews.
- Anthropic, "Effective harnesses for long-running agents", https://anthropic.com/engineering/effective-harnesses-for-long-running-agents :
  state lives in files and git, not in a session; every session starts cold and reads a progress file.
  Basis for `today.md` and for retiring the hand-off ritual.
- Claude Code docs, "Run prompts on a schedule", https://code.claude.com/docs/en/scheduled-tasks :
  session-scoped `/loop` and Cron tools fire only while the session is open; durable scheduling is OS
  cron, cloud or CI. Basis for keeping the tick in the OS crontab.
- Claude Code docs, "Manage costs", https://code.claude.com/docs/en/costs : long-lived sessions re-send
  their history and every wake-up re-pays it. Basis for "no standing driver session".
- Claude Code docs, headless mode, https://code.claude.com/docs/en/headless : `claude -p` with an
  explicit `--allowedTools` for unattended runs.
- Cole Medin, plain-bash factory template, `orchestrator.sh`:
  https://github.com/coleam00/skills/blob/main/.claude/skills/build-dark-factory/templates/runner/factory/orchestrator.sh :
  a cron dispatcher that "answers exactly one question, what should run right now, from a fixed
  priority order and the front matter of files on disk. No model is consulted"; a STOP file checked
  first; a stale-lock reaper; an ERR trap that writes `needs-human.md` so a dead dispatcher never looks
  like an idle one. Source of the picker, the off switch and the self-fault trap.
- Cole Medin, ai-software-factory, https://github.com/coleam00/ai-software-factory/blob/main/README.md :
  a slower `manager` role on its own schedule that keeps the backlog workable and finds empty laps and
  never-started runs; the scheduler starts a lap only when there is workable work. Source of part (b).
- Cole Medin, Archon, https://github.com/coleam00/Archon : a `wait` node raises one "attention item"
  (what, why, recommendation, choices). Source of the attention-item format in part (c).

Not adopted from those sources: GitHub issues as the queue (the toolkit's queue is a file), a new
service, and the "nobody reads the diff" stance (reviews stay).

### 3. Design

#### (a) The tick: one driver, a deterministic picker, a model only for judgement

`scripts/tick.sh` is the only thing cron runs. One run, in this order:

1. **STOP check** (part f). If the STOP file exists, log `paused: <reason from the file>` at most once
   an hour and exit 0. Nothing else runs, no model, no lock.
2. **Lock and lease.** `flock -n` on a lock file (a tick still running makes the next a no-op), then
   `lease.sh acquire orchestrator --holder tick`. A held lease means another driver
   (`loop-runner.sh --lane`, or a person driving by hand on purpose) is running: log and exit.
3. **Self-fault trap.** An `ERR`/`EXIT` trap that, on any non-zero exit of the script itself, adds one
   attention item (`tick failed: <step> exit <rc>`) and logs it. A dead tick must look different from
   an idle one.
4. **Reap** stale locks (G4) and record finished runners and landings into `queue.md` (script work:
   `runner.sh status` and the landing verdict files already say what finished).
5. **Pick** (`tick.sh pick`, no model). Reads `queue.md` and the manager's `today.md` Ready section,
   and starts lanes by rule:
   - a row is startable when its `starts` cell parses and holds: `now`; `after:<id>[,<id>]` (each named
     row DONE); `not-before:<UTC time>`; and it is not `attended` (a person starts it) and has no open
     attention item in `needs:Q<N>`;
   - order by the `p` (priority) cell, then file order;
   - skip a row whose owned paths (the brief's "Owned paths" globs) overlap any live lane's;
   - cap live writers at `pipeline.parallel.max_writers`; a `serial:<class>` cell (for example
     database revisions) allows at most one live lane of that class;
   - Ready rows in `today.md` that are not yet in `queue.md` are appended as QUEUED first, in
     `today.md` order;
   - a row whose `starts` cell does not parse is **skipped with the reason `unparsed`** and gets one
     attention item. A non-empty queue where nothing parses exits non-zero: an empty pick from a
     malformed file must not read as "nothing to do".
   Starting a lane is the existing `lanes.sh create` + detached `runner.sh start`
   (`references/tick-prompt.md` step 3 has the exact lines). `tick.sh pick --dry-run --json` prints
   `{started, skipped:[{lane, reason}], live, cap}` and changes nothing, so the rule is testable.
6. **Judge** (model, only when needed). Run `claude -p` with a short prompt (today's
   `tick-prompt.md` step 2 plus the land-failure rules) **only** if at least one of: a runner finished
   and is unreviewed; a fix round finished; a landing returned anything but `landed` or `target-moved`;
   a row needs a HOLD decision. Otherwise no model runs (the idle skip in `references/overseer.md` §7
   generalised: the condition is "judgement owed", not "a hash changed"). The model's tools are the
   reviewer dispatch, `runner.sh resume` for fix rounds, `merge-queue.sh land` and `queue.md` edits.
7. **Report.** One line to the tick log; one `runner.sh tick` event with the cost of the model call
   when there was one (the adopter could not audit tick cost because it was never recorded).

`queue.md` has one owner: the tick process (picker and judge run one after the other under the same
lock). The kick on a lane exit runs the same `tick.sh` under the same lock and STOP check, so it adds
no second driver; cap kicks per hour with one setting (the adopter's operator asked for a cap he could
change in one place).

New `queue.md` columns: `p`, `starts`, `serial`, `needs`. The free-text `starts when` and `notes`
cells stay for people; the picker reads only the structured ones.

#### (b) The manager: a slow refill pass that writes `today.md`

A headless run (`claude -p` with `references/manager-prompt.md`, a mid-tier model) on its own cron
lines, a few times a day (suggested: three on weekdays, one at weekends; set per repo). It:

1. reads the task list (`close-tasks.sh candidates`, `waves`), the newest plan files' open steps, the
   decision log, `queue.md` (read-only) and the merge-queue log since its last edition;
2. asks `next-work-advisor` for picks that do not overlap live lanes;
3. writes a brief for each pick from `references/brief-template.md` (the brief is what makes a row
   startable, so the manager keeps `max_writers + 2` rows briefed);
4. rewrites `today.md` (never appends) with fixed headings so the picker and the liaison read only the
   section they need:

```markdown
# Work list <date> <time> (edition N)
## Needs you        (open attention items, newest due first; max 5)
## Ready            | id | lane | p | starts | serial | owned paths | brief | reviewer tier |
## In flight        (copied from queue.md; the tick owns that file)
## Blocked          | lane | reason | clears it | since |
## Held             (built, waiting for an event the repo names)
## Landed since the last edition
## Stuck            (runs never started, runners with no commit for hours, empty laps)
## Plans running dry (fewer than max_writers + 2 approved steps left: ask the planner for plans)
```

`today.md` lives under `.claude/sessions/` or another gitignored path: no commits, no gate runs. One
writer: the manager. It never starts lanes and never edits `queue.md`; the picker turns its Ready rows
into QUEUED rows. When approved plan steps run out, no scheduler can refill the queue: the
"Plans running dry" section becomes an attention item for the planner session, raised before the
queue empties.

#### (c) Needs-human: one file, typed attention items, ask once

`HUMAN.md` stays the one needs-human file, written only through `scripts/human-questions.sh`. Each
entry becomes a typed attention item (Archon's format):

```markdown
## Q<N> · <what, one line>
- why: <what it blocks and since when>
- recommend: <the recommended choice, and why in one line>
- choices: <a> | <b> | <c>
- blocks: <lane ids or "none">
- due: <date or "none">
- source: <tick | manager | runner <lane> | planner>
- asked: <UTC time, written once by the liaison; empty until asked>
```

`add` gains `--why --choices --blocks --due`; `list --json` returns the fields; a new `mark-asked`
writes `asked` once. **One-time asks:** the liaison asks an item only while `asked` is empty; an item
whose `what` or `choices` change gets a new id and is asked again. The picker reads `blocks` to keep a
row from starting. Answers still leave through `record-decision.sh` into the decision log, so the
question advisor finds them next time.

#### (d) The liaison: a custom agent for updates only

`agents/liaison.md`, a custom agent definition (frontmatter `tools:` limited to Read, Grep, Glob,
Agent for the question advisor, and Bash entries for `tick.sh status`, `tick.sh pause|resume`,
`human-questions.sh list|answer|mark-asked` and `record-decision.sh`). The operator runs it as a
session when away from the desk. It:

- answers "where are we" from `today.md`, `tick.sh status --json` and the tick log, in a few lines;
- sends one phone push when "Needs you" holds a new item or one due within two days, **only when the
  push channel is live** (in Claude Code that is a session with Remote Control connected; a headless
  cron run has no such channel, which the adopter learned when a cron-run push silently did not
  arrive). With no live channel it says so in its reply and the item waits in `HUMAN.md`;
- drafts the open items through `question-advisor`, asks only what it approves, records each answer
  with `human-questions.sh answer` and `record-decision.sh`, and marks the rest `asked`;
- can pause and resume the tick for the operator (part f).

It never plans, brainstorms, writes briefs, edits code, edits `queue.md` or `today.md`, starts, reviews
or lands a lane. A request for any of those is answered with "open the planner session".

Verify before wiring: how a custom agent is started as a session (an `--agent` style flag, or the
agent picker), and how Remote Control and push notifications are exposed today, against the current
Claude Code docs (https://code.claude.com/docs/en/sub-agents and the Remote Control pages); do not
wire from memory.

#### (e) The planner: a separate, operator-run session

The operator opens it to brainstorm, write plans and task rows, and take decisions (`/brainstorm`,
`/sdlc` plan writing, the quiz skill if the repo has one). Rules: it does not hold the `orchestrator`
lease, does not start or land lanes, does not edit `queue.md` or `today.md`, and commits only when no
landing runs (G2). Its plans and rows feed the next manager edition. It needs no hand-off ritual: the
work list, the queue and the plan files carry the state.

#### (f) Off switch

- **Pause:** `bash scripts/tick.sh pause --reason "<why>"` writes the STOP file
  (`pipeline.loop.stop_file`, default `.claude/parallel/STOP`) with who, when and why. The tick and
  every kick check it first and do nothing. Runners already running finish and wait; a landing already
  past its gate finishes (never kill a landing between its gate and its compare-and-swap). The manager
  and the liaison keep running, because status stays useful while paused; `pause --all` stops the
  manager too.
- **Resume:** `bash scripts/tick.sh resume` removes the file and logs who resumed.
- **Hard off:** comment out the cron lines. `bash scripts/tick.sh cron-lines` prints them (it never
  installs, like `loop-runner.sh cron-line`).
- `tick.sh status` prints `PAUSED since <time>: <reason>` first when the file exists, so a paused loop
  never looks like a broken or idle one.

#### (g) Guardrails learned

| # | Guardrail | Where | The measured failure it prevents |
|---|---|---|---|
| G1 | **Refuse before the gate.** Every refusal that can be known before the gate is checked before it: lane paths dirty in the target tree (already done, `scripts/merge-queue.sh:305-325`), an `index.lock` present in the target tree, a commit gate or another landing running, the target tree held by a live session. After the gate, a transient refusal (a lock that clears) retries the cheap step (the read-tree), never the gate | `merge-queue.sh` | refused-target-worktree arrived after 1,080-1,475 s of gate (`scripts/merge-queue.sh:626-637` is after the gate) |
| G2 | **Don't commit during a land.** `merge-queue.sh land` holds a `merge` lease for its whole run; the planner's and liaison's commit paths wait for it; the tick never commits | `merge-queue.sh`, `lease.sh`, planner rules | target-moved caused by an interactive session committing while a gate ran |
| G3 | **Auto re-land once.** On `target-moved` the tick re-lands the same lane once without a model (rebase is cheap); a second `target-moved`, any conflict or any test failure becomes an attention item | tick script | a lane landed six hours late after a target move waited for a person |
| G4 | **Lane-worktree lock reaper.** Remove `.git/worktrees/*/index.lock` (and the main `.git/index.lock`) only when it is empty, older than 60 s and no `git` process has that worktree as its cwd; log every removal. Opt-in (`pipeline.loop.lock_reaper`), because it deletes a file | tick script | 3 lanes blocked 21-34 h on empty stale locks |
| G5 | **Gate budget sized to the measured suite.** `pipeline.parallel.gate_timeout_s` set from the merge-queue log (about 1.5 x the 95th-percentile gate duration), re-checked monthly; any hook timeout that wraps the gate sits above it with margin | `merge-queue.sh`, `references/merge-queue.md` | the adopter's suite took 1,402 s and its worst gate 1,630 s, while a commit-hook timeout was raised by hand during the run |
| G6 | **Kill the gate's process group on timeout.** Run the gate under `setsid`; on timeout `kill -TERM -- -<pgid>`, then `KILL` after a grace period. Today `test_attempt` (`scripts/merge-queue.sh:522-537`) has no timeout at all, and a plain child timeout leaves test workers orphaned to starve the next gate | `merge-queue.sh` | orphaned test workers ("too many lanes starve the test runner") |
| G7 | **A per-lane checklist for registry and ratchet tests.** `references/brief-template.md` gains a "Registries this repo pins" slot: for each kind of change (new table, new reading module, new script) the registry files to update and the test ids to run before reporting done. The project fills it once | brief template | 8 of 8 tests-failed attempts in a week were deterministic registry misses, each run twice |
| G8 | **Allowlist: read-only additions vs operator-only widenings.** `references/runners.md` gains the two lists below | runners reference | 48% of runner calls had a denial; most were read-only |
| G9 | **One row, one lane.** No combined rows; the picker refuses a row naming two lanes | picker | a combined row closed the wrong task |
| G10 | **Cost recorded per tick and per manager run.** | `runner.sh tick` event | tick cost could not be audited |

**G8, read-only additions** (they read and change nothing; a project may add them under its normal
allowlist rule): `Bash(stat:*)`, `Bash(wc:*)`, `Bash(head:*)`, `Bash(tail:*)`, `Bash(bash -n:*)`,
`Bash(shellcheck:*)`, `Bash(git rev-parse:*)`, `Bash(git ls-tree:*)`, `Bash(git cat-file:*)`,
`Bash(git hash-object:*)`, `Bash(git blame:*)`, and `Bash(docker compose <exact flags> config:*)` (it
parses, starts nothing). Two matching gotchas to document: `:*` matches on a space, so
`Bash(git update-index --chmod:*)` never matches `--chmod=+x` (prefer `git add --chmod=+x`, or list
the `=` form exactly); and never add `Bash(bash:*)`, which runs scripts.

**G8, operator-only widenings** (each widens write power; the operator rules on each, and the
orchestrator never adds them on its own): package adds (`uv add`, `npm install`; they rewrite lock
files; prefer a per-lane `runner.sh start --allowed-tools +"<exact command>"` for a brief that names
the dependency), container exec (`docker exec`; prefer a SELECT-only wrapper script allowed as one
entry), `git branch` (branches are shared by every worktree), `git push`, any rule over `.claude/**`
edits, and any script that deletes files (the G4 reaper is opt-in for this reason).

### 4. What to delete from today's toolkit flow

- `references/overseer.md` (101 lines): replaced by `references/autonomous-loop.md` (tick, picker,
  manager, liaison, planner, off switch, guardrails).
- `references/tick-prompt.md` steps 0, 3, 4 and the inbox lines of 6: the claim, the lane start and the
  refill leave the model. The prompt keeps step 2 and a slim step 5/6.
- `scripts/handoff-state.sh` `overseer-mark` / `overseer-claim`, the `/session-handoff --overseer`
  mode, `pipeline.loop.overseer` and its use in `scripts/loop-runner.sh:427-429`, and the
  `overseer-inbox.md` / `.cursor` files.
- The overseer's question sweep in `references/overseer.md` §1 moves, unchanged in substance, into
  `agents/liaison.md`.
- `next-up.md` (overseer §5): replaced by `today.md`'s Ready section.

### 5. Migration, in small steps, each with a rollback

One step per release; a repo adopts at its own pace. Each step is removable on its own (Anthropic's
remove-one-part-and-measure rule).

| Step | What | Rollback |
|---|---|---|
| 1 | `tick.sh pause|resume|status` and the STOP check, wrapping the existing model tick unchanged. Tests: STOP present → no model, no lock, exit 0; `status` prints PAUSED | delete the wrapper; cron calls the old entry |
| 2 | Guardrails G1, G3, G5, G6 in `merge-queue.sh`, and G4 as an opt-in tick step. Tests in `scripts/ci/test-parallel.sh`: refusal before the gate on a held lock; one re-land on target-moved; gate process group killed on timeout (a sleeping child is gone) | `git revert`; G4 is off by default |
| 3 | `tick.sh pick` with `--dry-run --json` and the new `queue.md` columns. Run it **beside** the model tick for a week in dry-run, logging where it and the model disagree | stop calling it |
| 4 | Switch lane starts to the picker; cut steps 3-4 from `tick-prompt.md`; the model runs only when judgement is owed | restore the two steps from git |
| 5 | Manager prompt and `today.md`; `human-questions.sh` attention-item fields; `agents/liaison.md`; G7 slot in the brief template; G8 lists in `references/runners.md` | each is additive; drop the cron line or the file |
| 6 | Retire the overseer: delete the pieces in §4, retarget `SKILL.md:263` (byte-neutral), bump the version, note the removal in `docs/` | `git revert` the release |

### Rulings and corrections (2026-12-07)

Operator rulings on this plan:

- **This round builds migration steps 1-3 only.** Step 3's picker runs in dry-run beside the model
  tick for a measured week in a live repo; steps 4-6 are decided after that week.
- **The overseer stays until step 6.** The rotation hook, `/session-handoff --overseer`, the inbox
  and `references/overseer.md` keep working and are deleted in one later release.
- **The liaison (step 5, later) is an agent run as a session** (`claude --agent liaison`, checked
  against the docs before wiring) with Read, Grep, Glob, Agent and plain Bash. Its "only these
  scripts" rule is prompt text and is documented as not enforced: an agent `tools:` list cannot
  scope Bash to commands, and a subagent cannot start the question advisor.
- **Kicks default on, capped at 4 an hour** (`pipeline.loop.kicks_per_hour`; 0 turns them off).

Corrections to the text above, checked at `88dff68`:

- `skills/orchestrate-parallel-agents/SKILL.md`'s body is 17,967 bytes, not 18,680 (frontmatter
  excluded). 33 bytes of room: SKILL.md edits stay byte-neutral or negative.
- A lock clearer already exists: `scripts/loop-runner.sh:252-271` (`sweep_debris`) covers the main
  index and `worktrees/*/index.lock`, but leaves every lock while **any** `git` process runs on the
  machine, which a busy multi-lane repo nearly always has. G4 is that sweep made per-worktree and
  shared, not a new reaper.
- The toolkit's locks are mkdir locks (`scripts/lease.sh:17`: `flock` is absent on stock macOS).
  The tick uses a mkdir lock, not `flock -n`.
- Owned paths are prose in `references/brief-template.md` today; the picker needs a fixed list.

Decided while planning (not operator rulings): the picker reads owned paths from the brief (open
question 2); `loop-runner.sh --lane` stays (open question 4); a push fallback is left to repos (open
question 5); `lands-when` (open question 6) waits for step 4.

### Implementation Steps

#### Phase 1 — Off switch and a tick wrapper (migration step 1)

1. **`scripts/tick.sh` (new): the one entry cron runs.** Subcommands:
   - `pause [--reason R] [--all]` writes the STOP file (`pipeline.loop.stop_file`, default
     `.claude/parallel/STOP`) as `by:`, `at:` (UTC), `reason:` and `all:` lines; `resume` removes it
     and logs who resumed; both log to `.claude/parallel/tick.log`.
   - `status [--json]` prints `PAUSED since <at> by <by>: <reason>` first when the STOP file exists,
     then the last tick log line, the `orchestrator` lease holder and the live runner count.
   - `run` checks the STOP file **before anything else** (no lock, no model; logs `paused: <reason>`
     at most once an hour; exit 0), takes a mkdir lock (`.claude/parallel/tick.lock.d` holding the
     pid; a live holder makes the run a no-op exiting 0; a dead holder's lock is reaped and logged),
     sets an `ERR`/`EXIT` trap that on the script's own non-zero exit adds one HUMAN.md item through
     `human-questions.sh add --source tick` (`tick failed: <step> exit <rc>`) and logs it, then runs
     the existing model tick **unchanged** in the foreground so the lock spans it:
     `runner.sh start tick-<YYYYMMDDHH> --prompt-file <pipeline.loop.tick_prompt, default .claude/tick.md>`
     with `--max-turns`, `--model` and `--allowed-tools` from `pipeline.loop.tick_max_turns`
     (default 80), `pipeline.loop.tick_model` (default `sonnet`) and `pipeline.loop.tick_allowed_tools`.
     The prompt still takes the `orchestrator` lease itself (that moves into the script at step 4).
     One log line per run: `<UTC> tick <ran|paused|busy|failed> ...`.
   - `kick` is `run` behind a per-UTC-hour counter (`.claude/parallel/tick-kicks`): past
     `pipeline.loop.kicks_per_hour` (default 4; 0 = off) it logs `kick skipped: cap N/h` and exits 0.
   - `cron-lines` prints the hourly crontab line for this repo and installs nothing (like
     `loop-runner.sh cron-line`).
2. **The kick on a lane or fix-round exit.** `scripts/runner.sh`'s detached run, when it ends, calls
   `bash <scripts>/tick.sh kick` in the background, unless the runner's name starts with `tick-` or
   `pipeline.loop.kicks_per_hour` is 0. A kick failure never changes the runner's own exit code or
   verdict.
3. **Config and docs.** New keys in `templates/project.json.example` and `docs/CONFIG.md`:
   `pipeline.loop.stop_file`, `pipeline.loop.kicks_per_hour`, `pipeline.loop.tick_prompt`,
   `pipeline.loop.tick_model`, `pipeline.loop.tick_max_turns`, `pipeline.loop.tick_allowed_tools`,
   `pipeline.loop.lock_reaper`, `pipeline.parallel.gate_timeout_s`. New
   `skills/orchestrate-parallel-agents/references/autonomous-loop.md` (off switch, `tick.sh`, kicks,
   the guardrails of phase 2, the picker dry-run of phase 3); `references/runners.md`'s "Scheduled
   runs" points the model tick at `tick.sh run` / `tick.sh cron-lines`. `SKILL.md` gains at most a
   byte-neutral pointer.
4. **Tests** (`scripts/ci/test-parallel.sh`, fake `claude`): STOP present → no lock dir, no runner
   start, exit 0, one `paused` line per hour; `status` prints PAUSED first; a held live lock → no-op;
   a dead holder's lock reaped; the trap writes one HUMAN.md item on a forced failure; the kick cap
   (5th kick in an hour skipped at cap 4; cap 0 skips all); `cron-lines` prints and changes nothing.

#### Phase 2 — Merge-queue guardrails (migration step 2)

5. **G1, refuse before the gate.** Before `test_attempt` (`scripts/merge-queue.sh:522`), when the
   target branch is checked out in a worktree, refuse with a new verdict `refused-target-busy`
   (exit 6) if that worktree's `index.lock` exists (resolve it with `git rev-parse --git-path
   index.lock`). After the gate, a `read-tree` failure whose error names `index.lock` retries the
   `read-tree` up to 3 times, 5 s apart, before the existing undo; the gate never re-runs.
6. **G5/G6, a gate timeout that kills the process group.** `pipeline.parallel.gate_timeout_s`
   (default 3600; 0 = no limit). Run the gate under `setsid` when present and kill its process group
   on timeout (`TERM`, then `KILL` after 30 s); verdict `tests-timeout`, exit 4. Without `setsid`
   (macOS, Git Bash) kill the child and its descendants best-effort and log that the group kill was
   unavailable. `references/merge-queue.md` documents sizing it at about 1.5x the 95th-percentile
   gate duration from the merge-queue log, with any wrapping hook timeout above it.
7. **G3, one automatic re-land.** `merge-queue.sh land ... --reland-on-moved`: on `target-moved`,
   run the land once more (rebase and gate) without a model; a second `target-moved` exits 5 as
   today. Off unless passed; `references/tick-prompt.md` step 2 passes it.
8. **G4, a per-worktree lock sweep.** `lanes.sh sweep-locks [--dry-run]`: for the main
   `index.lock` and each `worktrees/*/index.lock`, remove it only when it is empty, older than 60 s,
   and no `git` process has its cwd in that worktree (Linux `/proc/<pid>/cwd`; without `/proc`, leave
   it and warn). Log every removal; a non-empty lock older than 10 minutes is only warned about.
   `loop-runner.sh`'s `sweep_debris` calls it in place of its own lock loop, and `tick.sh run` calls
   it before the model tick. `pipeline.loop.lock_reaper` (default `true`, matching what
   `sweep_debris` already does) set to `false` turns both off.
9. **Tests** (`scripts/ci/test-parallel.sh`): a held target `index.lock` refuses before any gate
   output exists; a transient post-gate lock retries `read-tree` and lands; a sleeping gate with a
   child process is killed at the timeout and no child survives (skipped without `setsid`); one
   re-land on target-moved, a second exits 5; sweep-locks removes an empty stale lock while a `git`
   process runs in a **different** worktree, keeps one whose worktree has a `git` cwd, and keeps a
   non-empty one.

#### Phase 3 — Picker, dry-run only (migration step 3)

10. **`queue.md` gains `p | starts | serial | needs` columns** in the template block
    `loop-runner.sh init-tick` writes (`references/tick-prompt.md` "queue.md"), with their grammar
    documented there: `p` an integer (lower first); `starts` = `now` | `after:<lane>[,<lane>]` |
    `not-before:<UTC ISO time>` | `attended`; `serial` = empty or `<class>`; `needs` = empty or
    `Q<N>[,Q<N>]`. `references/brief-template.md` gains a fixed `Owned paths:` list (one glob per
    `- ` line) that the picker reads.
11. **`tick.sh pick --dry-run [--json]`**, no model, changes nothing. It applies §3(a) step 5's rules:
    QUEUED rows only; startable when `starts` holds, it is not `attended`, and no `needs` id is open
    in `human-questions.sh list --json`; order by `p`, then file order; skip a row whose brief's owned
    paths overlap a live lane's; cap at `pipeline.parallel.max_writers` live writers; one live lane per
    `serial` class; a row naming two lanes is refused (G9). Skip reasons: `unparsed`, `no-brief`,
    `no-owned-paths`, `overlap:<lane>`, `cap`, `serial:<class>`, `needs:Q<N>`, `waiting:<cell>`.
    Output `{started:[...], skipped:[{lane, reason}], live, cap}` (`started` = would start). A
    queue table without the new columns reports every QUEUED row `unparsed` and exits 0 in dry-run.
    Without `--dry-run` it refuses (exit 2: the picker starts lanes from step 4).
12. **Shadow log.** `tick.sh run` runs `pick --dry-run --json` before the model tick and, after it,
    appends one line to `.claude/parallel/pick-shadow.log`: the picker's would-start lanes, the lanes
    the model actually moved to RUNNING (queue.md before vs after), and `agree=yes|no`.
13. **Tests**: each `starts` form, `attended`, an open and a closed `needs` id, priority order,
    an owned-path overlap, the cap, a `serial` class, an unparsed cell, a missing brief, the two-lane
    refusal, the no-new-columns table, refusal without `--dry-run`, and one shadow-log line per run.

#### Sanity-check amendments (override the steps above where they differ)

Checked against the code at `88dff68` before implementing.

- **A1 Version.** Bump `.claude-plugin/plugin.json` and `extras/.claude-plugin/plugin.json` to
  `0.24.0` (one bump for phases 1-3; the version-freshness check fails without it).
- **A2 Unique tick runner name.** `runner.sh start` refuses a name that already has a session, so
  the tick runner is `tick-<YYYYMMDDHHMMSS>` (UTC), not `tick-<YYYYMMDDHH>`.
- **A3 Not configured is not a failure.** `tick.sh run` with no tick prompt file, or with neither
  `pipeline.loop.tick_allowed_tools` nor `pipeline.parallel.runner.allowed_tools` set, logs
  `tick not-configured: <what>` and exits 0 without a HUMAN.md item (`runner.sh start` exits 2
  without an allowlist).
- **A4 Trap scope.** The HUMAN.md item is for `tick.sh`'s own step failures only. A model tick that
  exits non-zero is logged `tick ran exit=<rc>` (3 = denials) and adds no item.
- **A5 Kick wiring.** `runner.sh` start/resume block in the foreground; callers detach them. The kick
  goes in `runner.sh`'s existing `on_exit` EXIT trap, for `start|resume|rotate` only, never for a
  `tick-*` runner, run detached (`setsid nohup`, or `nohup` without `setsid`) with output to the tick
  log, and never alters the runner's exit code or verdict. **Opt-in signal:** the kick is a no-op
  unless `.claude/parallel/tick.log` exists (this repo's cron runs `tick.sh run`) and the tick prompt
  file exists, so installing the release changes nothing in a repo whose cron still calls the old
  entry. The kick checks STOP and the tick lock **before** counting toward the hourly cap, so a
  lane exit during a running tick does not eat quota.
- **A6 Gate timeout default 0.** `pipeline.parallel.gate_timeout_s` defaults to 0 (no limit), so a
  live adopter's landings do not change on upgrade; the docs recommend about 1.5x the
  95th-percentile gate time. When set, `merge-queue.sh` holds its lease for at least
  `gate_timeout_s + 600` s (today's TTL is 3600).
- **A7 Re-land shape.** `merge-queue.sh` is straight-line code; `--reland-on-moved` wraps the
  rebase → gate → swap section in a loop (or function) run at most twice, keeps the lease across
  both, and writes one verdict file at the end. Add the flag to the header usage block and widen
  the `sed -n` range that prints it.
- **A8 Lock sweep without a regression.** `lock_reaper` defaults to `true` because `sweep_debris`
  already removes locks today (the guardrail table's "opt-in" predates that finding). With `/proc`:
  the per-worktree rule (empty, older than 60 s, no `git` cwd in that worktree). Without `/proc`
  (Git Bash, macOS): today's rule unchanged (older than 10 minutes and no `git` process at all;
  warn without `pgrep`). Update the existing sweep case in `scripts/ci/test-parallel.sh` and skip
  the `/proc` cases with a printed reason where `/proc` is absent.
- **A9 Verdict consumers.** Add `refused-target-busy` and `tests-timeout` to `scripts/events.py`'s
  queue results, and count `tests-timeout` with `tests-failed`; update the exit-code lists in the
  `merge-queue.sh` header and `references/merge-queue.md` (including its "as long as it takes"
  line), the `tests_failed` definition in `references/runners.md`, and the tick description in
  `docs/LOOP-HYGIENE.md`.
- **A10 Live lanes.** `runner.sh status` has no running field: live lanes come from `queue.md`
  states (RUNNING, IN REVIEW, FIX-n SENT, ACCEPTED, LANDING) and `lanes.sh list`.
- **A11 Owned paths.** The picker reads the brief's existing `## You own` bullet list; no new heading
  (this replaces step 10's `Owned paths:` list). A brief without that section is `no-owned-paths`.
- **A12 Columns.** `starts when` stays as the free-text column; `p | starts | serial | needs` are
  appended. New `tick.sh queue-columns` adds the four (empty) columns to an existing `queue.md`
  table, idempotent, so an adopter's queue can feed the shadow week; `init-tick` writes them for
  new repos.
- **A13 Reachability.** `SKILL.md` is untouched; `references/autonomous-loop.md` is reached from
  `references/runners.md` "Scheduled runs" and `references/merge-queue.md`.
- **A14 Usage parity.** Every `tick.sh` subcommand and `merge-queue.sh` flag cited in
  `references/tick-prompt.md` appears in that script's usage text (an existing test checks it).
- **A15 Portability.** JSON and time parsing go through `bash scripts/py.sh` (never bare `python3`,
  never GNU-only `date -d`); parsers strip a trailing CR from every cell; temp files stay under
  `.claude/parallel/`; tests print a skip reason when `setsid` or `/proc` is missing; the full
  `test-hooks.sh` runs on WSL.
- **A16 Cron line.** `tick.sh cron-lines` prints
  `0 * * * * cd "<abs repo>" && bash "<abs repo>/scripts/tick.sh" run >> .claude/parallel/tick.log 2>&1`.

### 6. Open questions

1. **Kick cadence vs hourly.** Lane-exit kicks make a 10-minute lane land in minutes instead of hours
   (`references/overseer.md` §7). Should the toolkit default to kicks on, with a per-hour cap, or off?
   The adopter capped self-started ticks at 4 an hour.
2. **Where the picker reads owned paths.** From the brief's "Owned paths" section (one source, already
   written) or from a `paths` column in `queue.md` (faster to parse, a second copy that can drift)?
   This plan assumes the brief.
3. **Manager model and cadence.** A mid-tier model three times a weekday is a guess. Measure cost per
   edition before recommending a default.
4. **Does the picker replace `loop-runner.sh --lane`?** Both pick by code. Keeping both is two pickers;
   folding `--lane` into `tick.sh` (with TASKS.md as the queue when no `queue.md` exists) is one. This
   plan keeps both until the picker has a measured week.
5. **Push channel.** The liaison can push only from a session with a live phone link. Is a
   repo-configurable fallback (an email or chat webhook) in scope for the toolkit, or left to repos?
6. **Night landings.** The tick lands at night under the standing rules. Should HOLD-style rows (land
   only after an external event) be a picker concept (`starts` vs a separate `lands-when`), so the
   judge never has to decide it?
