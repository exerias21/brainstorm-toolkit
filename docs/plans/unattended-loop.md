## Brainstorm Result: Unattended loop — a cron run that takes the next row in a fresh session

### Direction
Extend the existing `scripts/loop-runner.sh` instead of adding a new driver. A new `--lane` mode
(item mode) is started by the operator's own cron line. Each run checks the allowlist, sweeps
debris from an earlier run, and takes the `orchestrator` lease, exiting if the lease is held. Then,
while there is a row it can take, it:

1. opens a lane for the row;
2. starts a fresh runner with `runner.sh start` that runs `/sdlc` on the row and commits in its
   lane if the run ends green;
3. lands the lane with `merge-queue.sh land` and removes the lane.

It ends by recording `loop.tick`, releasing the lease and optionally sending one line to an overseer
session.

Phase 2 adds `--orchestrator <prompt-file>`: the same frame, but it starts a fresh orchestrator
session from a tick prompt. That is the bdt case, where plain `/sdlc` cannot route reviews by risk,
order revisions or land. Phase 2 is built from bdt's hand-made tick once it has run for a few days.

This is the conventional "gated tick" combined with the wildcards' shared finding: most hours
nothing happens, so code, not a model, decides whether there is work and which row it is. A model
runs only on a real item. It replaces the session-only `CronCreate` ticks, which die with their
session. It also replaces the manual `/session-handoff` → `/clear` → paste rotation seen in
bdt-rewrite: 1-2 rotations a day at 140k-240k context, and five overnight in-session ticks that
started no lanes.

### Conventions & reuse
- **Extend `scripts/loop-runner.sh`** (122 lines; batch mode stays the default; `--queue`,
  `--engine`, `--dry-run` and the no-progress stop are untouched). It is the shipped fresh-process
  runner: `scripts/loop-runner.sh:1-21`, documented at `docs/LOOP-HYGIENE.md:137-160`.
- **Lanes:** reuse `lanes.sh create <name>` and `lanes.sh remove`
  (`scripts/lanes.sh:50,113`). Pass `--no-task-row` so the lane adds no second TASKS.md row; the
  driver owns the picked row.
- **Runs:** reuse `runner.sh start <name> --prompt-file F --cwd <lane> --allowed-tools +...`
  (`scripts/runner.sh:86-92`). A per-row runner name (`loop-<slug>`) means every run starts fresh.
  No new "fresh without hand-off" option is needed, and the cost shows in `runner.sh report` under
  that name.
- **Landing:** reuse `merge-queue.sh land lane/<name> --no-task-row` (`scripts/merge-queue.sh:25`).
  It refuses to land with no test command and never pushes.
- **Claim:** reuse `lease.sh acquire|renew|release orchestrator --holder loop-runner --ttl 7200`
  (`scripts/lease.sh` header).
- **Questions and parked rows:**
  - Questions: reuse `close-tasks.sh add --text ... --unless NEEDLE` (the `add` parser in
    `scripts/close-tasks.sh`) to write a `_manual_` row.
  - Parking an existing row: use the new `tag --add manual` (step 1).
- **Liveness:** reuse the `loop.tick` event (`scripts/events.py:102`, emitted by `runner.sh tick`
  at `scripts/runner.sh:220-225`).
- **Allowlist:** reuse `runner.sh check-allowlist` (0.21.0).
- **Doctor:** follow the `doctor_line <check> ok|warn|fail|skip <detail>` shape
  (prose at `scripts/lanes.sh:120-133`; function near `scripts/lanes.sh:486`).
- **Status:** follow the `/sdlc-status` Runners line (`skills/sdlc-status/SKILL.md:53-60`).
- **Landing outcome:** read `merge-queue.sh land --verdict-file` instead of parsing stdout. Exit 2
  is a conflict and exit 3 is a held merge lease (`scripts/merge-queue.sh:46-53,246`).
- **Python:** call it through `scripts/py.sh` only (GOTCHAS "Headless / subprocess tooling").
- **Tests:** add cases to `scripts/ci/test-parallel.sh`, which already has throwaway repos and a
  fake `claude` (`scripts/ci/test-parallel.sh:579`). loop-runner.sh has no tests today.
- **New (justified):** `close-tasks.sh next`. No command today prints "the next row this loop
  should take". `waves --gate` reports only whether action items are enabled, and queue-mode's
  selection rule (`skills/sdlc/templates/queue-mode.md:22-33`) lives in prose only.

### Premises
- `scripts/loop-runner.sh` makes no git commits, takes no lease, uses no worktree and emits no
  event: `scripts/loop-runner.sh:17-21,79-89`.
- `runner.sh tick` exists and only records a `loop.tick` event with `lanes_open` and
  `needs_operator`: `scripts/runner.sh:220-225`. So the new mode must not reuse the name `tick`.
- A headless `claude -p` run can see local interactive sessions and has SendMessage, but only for
  sessions on the same machine. Tested 2026-12-02: a run on Windows listed `bt-tk` and three
  others, but not the WSL Orch-agent.
- Nothing in the toolkit removes a stale `.git/index.lock` (`grep index.lock scripts/*.sh` → no
  hits). bdt lost about 8 landings to one in a day.
- Claude Code's in-session cron (`CronCreate`) is session-only and "dies when Claude exits", so it
  cannot carry an unattended loop (bdt transcript 2b085b2f).

### Baseline & exit measurement
- `bash scripts/ci/test-hooks.sh`: today 743 ok / 0 failed on Linux. Exit: still 0 failed, plus the
  new loop-runner cases.
- Exit: in a scratch repo with a fake `claude` and two plain rows, one `bash scripts/loop-runner.sh
  --lane` run lands both rows as two commits on the target. It leaves no lane, branch or lease
  behind, writes one `loop.tick` event, and both rows end `[x]`.

### Pins and forward behaviour
- Pin: `bash scripts/loop-runner.sh` with no new flag behaves exactly as today. Guarded by a
  `--dry-run` case asserting the batch command line.
- Pin: `merge-queue.sh` stays the only script that writes the target ref. The runner commits only on
  its lane branch, and nothing pushes. Guarded by the two-rows `test-parallel.sh` case: the target
  advances only by the landed lane commits, and a bare `origin` remote's refs are unchanged.
- Pin: `/sdlc` stays write-free. The runner prompt does the commit, after `/sdlc` reports green.
  Guarded by a `test-parallel.sh` case asserting the generated prompt file contains the literal
  no-git-writes guard sentence (the one `stage-2-implement.md` uses) and `git restore -- TASKS.md`.
- Forward: new keys `pipeline.loop.overseer` and `pipeline.loop.max_row_failures` (default 2).
  Phase 2 adds `models.orch_tick` (default `opus`, the operator's call) and `pipeline.loop.tick.*`.

### Implementation Steps

#### Phase 1 — item mode

1. **Row primitives in `close-tasks.sh`: `next`, `mark`, and a `manual` tag.** Today nothing can
   set an existing row's state. `tag` writes only `after`, `conflicts`, `lane` and `bug`
   (`scripts/close-tasks.sh:204`), `close` flips only `[~]` rows found by plan key or an ids file,
   and `add` only appends.
   - **`mark --row NEEDLE --state open|active|done`** sets `[ ]`, `[~]` or `[x]` on one row. Like
     `tag`, NEEDLE must match exactly one row as a whole token. `done` moves the row to ## Done with
     a `_completed_at:` stamp, exactly as `close` does.
   - **`tag --add manual --evidence REASON`** extends the `tag` whitelist with a valueless
     `manual`, so a parked row gets `_manual_`.

   **`next`** prints the one row the loop should take next, as JSON
   `{line, text, slug, state}`, or `{}` with exit 0 when there is none.
   - Rule: Active / Pending section only; `[~]` before `[ ]`; then priority `(P0)`-`(P3)`; then
     file order.
   - Waves gate, as queue-mode does: when `close-tasks.sh waves --gate` reports action items
     enabled, pick only from the `now` wave, and an empty wave prints `{}` (no fallback to priority
     order). That keeps queue-mode's behaviour intact once it cites `next`.
   - Skip `_manual_` rows, `_bug_` rows that need triage, rows whose `_after:` row is still open,
     and rows named in `.claude/parallel/loop-failures.tsv` at or past `max_row_failures`.
   - `slug` is a lane-safe name derived from the row: `[a-z0-9-]`, at most 40 characters, not
     starting with a dot (`scripts/runner.sh:294`). On a collision, append `-2`, `-3` and so on.
   - Reuse `parse_row` and the trailer helpers, and the rule text from `queue-mode.md:22-33`. Make
     queue-mode cite `next` rather than restate the rule.
   - Files: `scripts/close-tasks.sh`, `skills/sdlc/templates/queue-mode.md`, `scripts/ci/test-hooks.sh`

2. **`loop-runner.sh --lane` (item mode).** Pre-flight first:
   - `runner.sh check-allowlist` on the item allowlist; a dead pattern adds a `_manual_` row and
     exits 2.
   - Debris sweep: remove `loop-*` lanes that are already landed (`lanes.sh remove` without
     `--force`). Delete `.git/index.lock` or `.git/worktrees/*/index.lock` only when it is older
     than 10 minutes and no `git` process is running (`pgrep -x git`); otherwise warn.
   - `lease.sh acquire orchestrator --holder loop-runner --ttl 7200`; if the lease is held, record
     `loop.tick` and exit 0.

   Then loop, up to `pipeline.loop.max_items` per run (the existing `--queue` key, default 5; its
   comment in `project.json.example` and `docs/CONFIG.md` is widened to cover item mode):
   1. `close-tasks.sh next`; none means stop.
   2. `close-tasks.sh mark --state active` on the row in the main TASKS.md.
   3. `lanes.sh create loop-<slug>-<n> --no-task-row`. `<n>` is the attempt number from
      `loop-failures.tsv`, because `lanes.sh create` and `runner.sh start` both refuse a name that
      already exists (`scripts/lanes.sh` create refuses an existing branch or directory; `runner.sh
      start` on a name with a recorded session resumes it instead of starting fresh).
   4. `runner.sh start loop-<slug>-<n> --cwd <lane> --tools Bash,Read,Edit,Write,Glob,Grep,Skill,Agent,TodoWrite --allowed-tools +Skill,Agent,Bash(git add:*),Bash(git commit:*),Bash(git restore:*) --prompt-file <generated>`.
      - The default lean tool set (`scripts/runner.sh:48-50`) loads no Skill and no Agent, so
        `/sdlc` could not run or dispatch its stages. `--allowed-tools` only approves a tool; it
        does not load it.
      - The prompt: run `/sdlc "<row text>"`. If Stage 5 is green, run
        `git restore -- TASKS.md` (when tracked), then `git add -A -- . ':!TASKS.md' ':!.claude'`,
        then `git commit` with the suggested message. Write any operator question to
        `.claude/parallel/loop-questions/<slug>.md` in the MAIN worktree, at an absolute path the
        driver passes.
      - Why exclude TASKS.md: the driver's uncommitted `[~]` edit in main would overlap a lane
        commit that touches TASKS.md, and merge-queue refuses such a landing
        (`scripts/merge-queue.sh:305-324`).
      - The `/sdlc` envelope lands lane-local under `<lane>/.claude/pipeline/` and is never
        committed. `/sdlc-status`'s Pipeline line therefore does not see item-mode runs; the new
        Loop line covers them.
   5. If the lane has a new commit: `merge-queue.sh land lane/loop-<slug>-<n> --no-task-row --verdict-file <tmp>`.
      - **Landed:** `close-tasks.sh mark --state done`, then `lanes.sh remove --force`. The landing
        is confirmed by the verdict file, and `--force` is needed because `/sdlc` leaves untracked
        files in the lane (`scripts/lanes.sh:914`). Clear the row's failure count.
      - **Exit 3 (merge lease held) or exit 6 (target folder dirty on the lane's paths):**
        `mark --state open`, no failure count, log a warning; retry next run. The lane stays.
      - **Exit 2 (conflict), test failure, or no commit (`/sdlc` not green):** count a failure
        (below).
   6. A failure: increment the row's count in `loop-failures.tsv`, leave the lane for inspection,
      and `mark --state open`. At `max_row_failures`, run `close-tasks.sh tag --add manual
      --evidence <reason>`.
   7. Turn each question file into a `_manual_` row (`close-tasks.sh add --unless <slug>`).
   8. `lease.sh renew`.

   Finish with `runner.sh tick --lanes-open N --needs-operator M`, then `lease.sh release` in an
   EXIT trap so a crash still releases.
   - Turns: `runner.sh`'s default of 200, since an `/sdlc` run needs more than 80. No new dollar cap;
     `runner.sh`'s existing per-call budget applies.
   - Portability:
     - Call Python only through `scripts/py.sh`.
     - Guard `pgrep`, which Git Bash lacks: the lock sweep only warns there.
     - The script must still pass `test-hooks.sh` on Windows Git Bash even though cron is
       Linux/WSL only.
   - Log one line per action to stdout; cron redirects it.
   - Temp files (generated prompt, verdict file) live under the main worktree's `.claude/parallel/`,
     never `/tmp` (Git Bash `/tmp` is not Windows Python's), written LF-only; strip `` when reading
     TASKS.md rows and the tsv. The prompt carries the no-git-writes guard sentence for `/sdlc` and
     its sub-agents, with only the final add/commit/restore allowed.
   - Any other nonzero `land` exit counts a failure.
   - Tests (`test-parallel.sh`): a fake `claude` that makes a commit in its cwd, plus a fixture
     `gate_command`, covering:
     - two rows landed;
     - a non-green row counted and then tagged `_manual_`;
     - exit 3 retried without a failure count;
     - a held lease exits 0;
     - a run killed mid-loop still releases the lease (EXIT trap);
     - the argv carries `Skill`;
     - batch mode's `--dry-run` line is unchanged.
   - Files: `scripts/loop-runner.sh`, `scripts/ci/test-parallel.sh`

3. **`loop-runner.sh cron-line`.** Print a crontab line for this repo and never install it:
   `M * * * * cd <repo> && PATH=<dir of claude>:$PATH bash scripts/loop-runner.sh --lane >> .claude/parallel/loop-cron.log 2>&1`.
   - Before printing, it runs `check-allowlist`, confirms `claude` resolves to an absolute path, and
     warns if `pipeline.parallel.gate_command` is unset (merge-queue would refuse every landing).
   - `--minute M` sets the minute (default 17).
   - Files: `scripts/loop-runner.sh`, `scripts/ci/test-parallel.sh`

4. **Overseer reporting (optional).** When `pipeline.loop.overseer` names a session and the run
   landed something, parked a row or added a question, start one short call:
   `claude -p --model haiku --allowed-tools "ToolSearch,SendMessage" "Send <overseer> this exact text: <summary>"`.
   - The summary is one line: landed N (row titles), parked M, questions K, next row.
   - Silence when nothing changed. A failed send logs a warning and changes nothing; the files
     remain the record.
   - Files: `scripts/loop-runner.sh`, `templates/project.json.example`, `docs/CONFIG.md`

5. **Liveness.**
   - `lanes.sh doctor` gains a `loop` check: skip when no `loop.tick` has ever been recorded; warn
     when the last one is 3 hours old or more; fail when the lease holder is `loop-runner` and the
     lease expired over an hour ago (a run died without releasing it).
   - `/sdlc-status` adds `Loop: last tick <N>m ago, landed today <K>` from `events.v1.jsonl`, with a
     stale warning at 3 hours or more. Omit the line when there are no tick events.
   - Files: `scripts/lanes.sh`, `skills/sdlc-status/SKILL.md`, `scripts/ci/test-parallel.sh`

6. **Docs, config and skill pointer.**
   - `docs/LOOP-HYGIENE.md`: an "Unattended item mode" section (cron line, morning review of local
     commits, never push, same-machine and same-permission-mode overseer requirements, failure
     tsv).
   - `skills/orchestrate-parallel-agents/references/runners.md`: a "Scheduled runs" section.
   - `skills/orchestrate-parallel-agents/SKILL.md`: the body is at 17985 of its 18000 bytes. Reword
     an existing §12 sentence to carry a pointer to `references/runners.md` "Scheduled runs", and
     put the rest there: an in-session cron tick dies with its session (use `loop-runner.sh
     --lane` from cron), and an interactive orchestrator takes the `orchestrator` lease while it
     starts or lands lanes. Net bytes must not grow.
   - The `loop-runner.sh` header (lines 17-21) and `docs/LOOP-HYGIENE.md` say "makes no git
     commits". Reword both: batch mode still makes none, and in `--lane` mode the runner commits
     on its own lane branch only.
   - `scripts/sync-global.sh` already copies `scripts/` minus `scripts/ci`
     (`scripts/sync-global.sh:12`), so no parity change is needed. Confirm `setup-roundtrip.sh`
     still passes.
   - `README.md` Supporting scripts; `templates/project.json.example` (`pipeline.loop.overseer`,
     `pipeline.loop.max_row_failures`); `docs/CONFIG.md`.
   - Record the runner-commits-in-lane ruling and the item-mode git-write boundary in DECISIONS.md.
   - Bump to 0.22.0 in `.claude-plugin/plugin.json`, `extras/.claude-plugin/plugin.json` and
     `.claude-plugin/marketplace.json`.
   - Files: `docs/LOOP-HYGIENE.md`, `skills/orchestrate-parallel-agents/references/runners.md`,
     `skills/orchestrate-parallel-agents/SKILL.md`, `README.md`, `templates/project.json.example`,
     `docs/CONFIG.md`, `.claude-plugin/plugin.json`, `extras/.claude-plugin/plugin.json`,
     `.claude-plugin/marketplace.json`

7. **Dogfood.** Run phase 1 overnight from cron on a scratch repo, then on one real low-risk
   backlog. Compare landings, parked rows and cost with `runner.sh report`.
   - Files: none (manual)

#### Phase 2 — orchestrator mode (after bdt's hand-built tick has run a few days)

8. **`loop-runner.sh --orchestrator <prompt-file>`.** Same pre-flight, lease and finish as item
   mode, but in place of the row loop:
   - **Fingerprint gate:** hash runner `status.json` files, the event count, lane verdicts, TASKS.md
     and the lease table, and store the hash after each model run. If it is unchanged and the last
     model run is under `pipeline.loop.tick.force_every_hours` old (default 4), record `loop.tick`
     and exit.
   - **Model run:** otherwise start a fresh runner from the prompt file, with `models.orch_tick`
     (default `opus`, `models.cap` applies) and `--max-turns` from `pipeline.loop.tick.max_turns`
     (default 80).
   - Files: `scripts/loop-runner.sh`, `templates/project.json.example`, `docs/CONFIG.md`,
     `skills/sdlc/templates/models.md`, `scripts/ci/test-parallel.sh`

9. **Tick prompt template.** `skills/orchestrate-parallel-agents/references/tick-prompt.md`, plus
   `loop-runner.sh init-tick`, which copies it to `.claude/tick.md`. Steps:
   - re-measure state, never recall it;
   - send finished runners to their verifier;
   - land ACCEPTs through merge-queue;
   - start the next queued lane if under `max_writers`;
   - turn questions into `_manual_` rows;
   - end with `runner.sh tick` counts.

   Seed it from bdt's `.claude/skills/orch-agent/tick.md`, with the bdt-specific steps removed.
   - Files: `skills/orchestrate-parallel-agents/references/tick-prompt.md`, `scripts/loop-runner.sh`

   **9a. The queue file and the refill step.** The template drives lanes from a queue file,
   `.claude/parallel/queue.md`: one markdown table, columns `lane | row | state | starts when |
   reviewer | notes`. `row` is a unique substring of the TASKS.md row. States: QUEUED, RUNNING,
   IN REVIEW, FIX-n SENT, ACCEPTED, LANDING, DONE <sha>, BLOCKED (<why>), LAND FAILED (<why>).
   The template carries an empty copy of that table (a fenced block `init-tick` writes to
   `.claude/parallel/queue.md` when the file is absent).
   - **Refill step** (after "start the next lanes"), run by whoever runs the prompt (the cron tick
     or an interactive overseer). It runs only when QUEUED plus RUNNING rows are under
     `max_writers`:
     1. Close owed rows: for each `DONE <sha>` row whose TASKS.md row is still open,
        `close-tasks.sh mark --row <row> --state done`.
     2. Pick rows with `close-tasks.sh next`, which applies the selection rule and the skips. Then
        skip any row whose files overlap a RUNNING or QUEUED lane's owned paths, or that needs an
        operator decision. That row becomes a `_manual_` question row through `close-tasks.sh add`
        instead.
     3. For each picked row, write `.claude/parallel/briefs/<lane>.md` from `references/brief-template.md`
        (owned and forbidden paths, reviewer tier by risk), then append a QUEUED queue row with a
        "starts when" note the next tick can check.
     4. Log one line: what was queued, and what was skipped and why.
   - The prompt notes that a rule needing judgment (risk tier, path overlap) is why refill is a
     model step and not a script, and that a repo may restrict refill to the interactive overseer
     by deleting the step from its `.claude/tick.md`.
   - **How the template runs without step 8** (sanity-check findings, decided):
     - Run command (manual, or a cron line the operator writes; documented in runners.md, no new
       config key): `bash scripts/runner.sh start tick-<YYYYMMDDHH> --prompt-file .claude/tick.md
       --max-turns 80 --model <tier> --allowed-tools <list>`. `models.orch_tick` stays a step 8
       key and is not added now.
     - Claim: the prompt's first step is `lease.sh acquire orchestrator --holder tick --ttl 3600`.
       When the lease is held, it logs `skipped: lease held by <holder>` and stops. Its last step
       releases the lease. This keeps the tick from racing `loop-runner.sh --lane` or an
       interactive orchestrator.
     - Start a lane: `lanes.sh create <lane> --no-task-row --brief <brief>`, then start the
       runner detached, because `claude -p` kills its own background jobs on exit:
       `setsid nohup bash scripts/runner.sh start <lane> --cwd <lane dir> --prompt-file <brief> > .claude/parallel/runners/<lane>.out 2>&1 &`.
       `loop-runner.sh --lane`'s create/start/land sequence is the model.
     - Land: `merge-queue.sh land lane/<lane> --no-task-row --verdict-file .claude/parallel/land-<lane>.json`.
       The verdict file gives `result`; the sha for `DONE <sha>` comes from the `new` field of
       `merge-queue.sh log 1` (the verdict carries no sha).
     - Lane identity: `--no-task-row` everywhere. `queue.md` is the only lane ledger, because a
       lane's active TASKS row would otherwise rank first in `close-tasks.sh next`. The `row` cell
       holds a substring of the `text` that `next` returned; `mark --row` takes it as the needle.
     - Questions: `close-tasks.sh add --text "Question from the tick: <q> _manual_" --unless <needle>`.
     - Reviewer: dispatched with an explicit `model`, Opus for money, rank, personal data,
       security, migrations and public routes and Sonnet otherwise, printing `model: <tier>
       (cap: <cap|none>)` first. The reviewer prompt carries the no-git-writes guard sentence.
     - Caps: live lanes (RUNNING through LANDING rows) are at most `pipeline.parallel.max_writers`.
       The tick's own runner never counts. Refill runs when QUEUED plus live lanes are under that
       cap. Finish with `runner.sh tick --lanes-open <live lanes> --needs-operator <BLOCKED rows plus open question rows>`.
   - `init-tick` runs before any pre-flight or lease, and finds the template relative to the
     script (`$HERE/../skills/orchestrate-parallel-agents/references/tick-prompt.md`, with the
     same fallbacks other scripts use). The orchestrate SKILL.md is over its byte budget, so it
     gets no new text; the pointer goes in runners.md only.
   - `init-tick` refuses to overwrite an existing `.claude/tick.md` or `queue.md`.
   - Tests: `init-tick` writes both files, and refuses an existing one. The template cites only
     subcommands that exist (`close-tasks.sh next|mark|add`, `lanes.sh create`, `runner.sh`,
     `merge-queue.sh land`, `lease.sh`).
   - Files: `skills/orchestrate-parallel-agents/references/tick-prompt.md`, `scripts/loop-runner.sh`,
     `skills/orchestrate-parallel-agents/references/runners.md` ("Scheduled runs" points at the
     template), `scripts/ci/test-parallel.sh`

   **What bdt's hand-built tick taught (installed 2026-12-02, bdt commit `add50f8`):**
   - `claude -p` kills its background Bash jobs on exit. Lane starts, fix rounds and landings must
     run detached through driver subcommands; a reviewer sends a fix round and the next tick reviews it.
   - Claude warns that `Write(path)` allow rules are ignored (`Edit(path)` covers writes), and that
     `git -C <path>/*` wildcard rules allow option injection. The template's allowlist uses neither.
   - The lane cap must count lanes still in setup (dependency installs) as well as live runners,
     or a tick over-starts lanes.
   - A repo whose edit hook blocks paths claimed by other live sessions needs the tick to register
     a session id as the owner of the queue file and pass the same id to `claude --session-id`.
     The tick skips when a live non-tick session holds that file.
   - `crontab <file>` failed on a long path; `crontab - < file` worked. Note it in the
     `cron-line` output.

### Cross-Module Touchpoints
- **`/sdlc`:** item mode runs it unchanged inside a lane. `queue-mode.md` starts citing
  `close-tasks.sh next`.
- **`/sdlc-status`:** new Loop line (step 5).
- **`/orchestrate-parallel-agents`:** lanes, leases, runners and merge-queue are reused; the skill
  gets one pointer line.
- **`/repo-onboarding --parallel`:** could offer the cron line after `doctor` passes. That is a
  follow-up row, not this plan.
- **bdt-rewrite:** orch-agent is building its own hand-made tick now (brief sent 2026-12-02). Its
  `tick.md` and logs feed phase 2.

### Open Questions
Calls I made myself (correct me if wrong):
- **Runner names.** Runner names of the form `loop-<slug>-<attempt>` make every run fresh, so I
  dropped the "start fresh without a hand-off" option from the earlier draft.
- **Effort.** Phase 1 is larger than its step count suggests: three new `close-tasks.sh` primitives
  plus the driver, which is roughly twice a plain script change. See Step 7.5's size line.
- **Turn limit.** Item mode keeps `runner.sh`'s 200-turn default. The 80-turn limit is for phase 2's
  orchestrator only.
- **Lock sweep.** The index.lock sweep is Linux/WSL only (`pgrep`); elsewhere it only warns.
- **Executable bits in lane commits.** With `core.filemode=false` (common on Windows checkouts), a
  new script is committed as 100644. The runner prompt tells the runner to use
  `git add --chmod=+x` for new executables (bdt hit this on 2026-12-02).
- **Questions from inside a lane** go through a file the driver turns into a row, so `/sdlc` never
  writes TASKS.md from a lane.

Still open:
- **Overseer delivery** when the overseer runs in a different permission mode: messages wait for the
  operator's approval. The docs say so; no code handles it.
- **Windows without WSL** (Task Scheduler) is out of scope. It is a follow-up row.

### Appendix: Alternatives Considered
- **A. Always-on tick.** Not chosen: it pays for a model run every idle hour.
- **C. Rules in code.** Not chosen: the orchestration rules would be written twice (prose and code)
  and drift apart, the failure the deleted 1,398-line Workflow showed.
- **New `scripts/orch-tick.sh`.** Not chosen: `loop-runner.sh` already runs fresh processes per
  batch, so a second script would overlap it.
- **Extend `runner.sh tick` with `--run`.** Not chosen: it mixes "record a pass" with "perform a
  pass".
- **Cron of bare `claude -p "/sdlc --queue 1"`.** Not chosen: with no lane or commit step,
  uncommitted work piles up across items, and it cannot land.
- **Pause file instead of a lease.** Not chosen: easy to forget, which leaves the loop stopped.
- **Per-run and daily dollar caps.** Not chosen: the operator declined caps. Only the turn limit
  stays.
- **Driver-side commit, or `merge-queue.sh --commit-lane`.** Not chosen: the runner already commits
  in its own lane. That keeps the toolkit's scripts writing refs in one place only and keeps
  `/sdlc` write-free.
- **Wildcard (First Principles): "the filesystem is the orchestrator".** Partly adopted: code picks
  the row and decides whether there is work. Not adopted: no lease (the lease is needed to coexist
  with an interactive session).
- **Wildcard (Inversion): context budget governor.** Partly adopted as item mode's "no model unless
  there is a row". The full rule table in code was rejected for drift.
- **Wildcard (Cross-domain): shift charge nurse.** Adopted in spirit: re-measure, never recall; one
  action per item. Not adopted: a separate board file, since TASKS.md and the event log are already
  the board.
- **Wildcard (Constraint removal): zero-judgment tick.** Adopted as the phase 2 fingerprint gate.
- **Ralph loop with `--dangerously-skip-permissions`.** Not chosen: keep runner.sh's allowlist.
- **Claude Code `/goal` or in-session `CronCreate`.** Not chosen: both keep one session growing,
  which is the original problem.
- **Cloud `/schedule`.** Not chosen: a cloud agent cannot reach local worktrees, databases or lanes.
