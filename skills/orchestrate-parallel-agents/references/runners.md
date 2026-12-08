# Managed headless runners (`scripts/runner.sh`)

A runner is a named worker that runs as one `claude -p --output-format json` call per task and
exits. Nothing stays running between tasks, so an idle runner costs nothing. Its state is in
flat files under `.claude/parallel/runners/<name>/` (gitignore `.claude/parallel/`):

| File | Holds |
|---|---|
| `status.json` | current `session_id`, `cwd`, model, allowlist, `rotate_at`, last `context_tokens`, calls, cost, every session id it has had |
| `events.jsonl` | one line per call: time, mode (fresh/resume), session, context, `cost_usd` (this call), `session_cost_usd` (the session's running total, which is what `total_cost_usd` reports on a resume), denials, and the `allowed_tools` and `tools` in force |
| `denials.jsonl` | every permission denial, verbatim |
| `handoff-<n>.md` | the hand-off note written at each rotation |
| `last-prompt.md` | the prompt of the last call (sent on stdin) |
| `last-result.md` | the full final message of the last call (stdout carries only a summary) |
| `verdict.json` | `exit`, `result` (ok, denied, error, refused), `denials`, `session_id` of this invocation; removed when `runner.sh` starts, so a missing file means it did not finish |

## Commands

```bash
bash scripts/runner.sh start api --cwd <lane path> --prompt-file .claude/parallel/briefs/api.md \
  --allowed-tools "+Bash(npm --prefix api test:*)" \
  --task T-12 --model M [--max-turns 200] [--max-budget-usd 5] [--rotate-at 180000]
bash scripts/runner.sh resume api --prompt "Review feedback: ..."   # same session, same task
bash scripts/runner.sh resume api --prompt-file next.md --task T-13 # new work item
bash scripts/runner.sh resume api --prompt-file fixup.md --fresh    # hand off, start clean
bash scripts/runner.sh rotate api      # write a hand-off now; next call starts fresh
bash scripts/runner.sh status          # one line per runner
bash scripts/runner.sh report [--json] [--since 2026-11-23]   # by runner and task; per day in JSON
bash scripts/runner.sh resume api --prompt-file fix.md --reason review_fix  # [--lane <name>]
bash scripts/runner.sh tick --lanes-open 3 --needs-operator 1  # one orchestrator loop pass
```

`--task <id>` is stored in `status.json` and written on every `events.jsonl` line until another
`--task` replaces it. `report` reads only the JSONL files, which stay the source of truth; a
database, if ever wanted, would be built from them.

`--model M` is optional. Without it a fresh session uses `models.runner` from
`.claude/project.json` (default `sonnet`, lowered by `models.cap` when set). The model is
recorded in `status.json` next to the `session_id` (`model`, `model_source`: flag, config,
default or recorded); a resumed session keeps its recorded model unless `--model M` is passed
again, and the fresh session after a rotation re-reads `models.runner`. Each call prints
`model: <m> (cap: <cap|none>, source: <source>)`.

Run `start`/`resume` with `run_in_background` and wait for the notification. Then read the
summary line and, only if needed, `last-result.md`. **Do not pipe it** (`runner.sh ... | tail`):
the exit code you see is then `tail`'s, and a run that hit denials (exit 3) reads as 0. The
first trial's exit 3 was masked exactly this way.

## Flags it passes (checked against `claude --help` and live calls, 2026-11-15 and 2026-11-23)

`-p --output-format json`, `--resume <session_id>`, `--model M`, `--permission-mode` (default
`dontAsk`), `--allowed-tools`, `--max-turns` (accepted by `claude -p` though not listed in
`--help`), `--max-budget-usd`, and, when the installed `claude` lists them,
`--permission-prompts none`, `--tools <set> --strict-mcp-config` and
`--exclude-dynamic-system-prompt-sections`. The prompt goes on **stdin** from
`last-prompt.md`, never as an argument. A session is stored per working folder, so the runner
always runs in its recorded `cwd`.

**Lean start (default).** Measured on one Haiku turn, 2026-11-23: a runner started with no
extra flags carried **36.9k** tokens of context before reading its brief (every connected MCP
tool, the full built-in tool set); with `--tools Bash,Read,Edit,Write,Glob,Grep
--strict-mcp-config --exclude-dynamic-system-prompt-sections` it carried **9.3k**, and every
later turn pays that difference again. `--tools` alone was worse (58.4k: MCP tools then load up
front), so the two always go together. `--exclude-dynamic-system-prompt-sections` moves the
cwd and git status out of the system prompt, so runners in different lanes share its cache.
The set comes from `--tools`, else `pipeline.parallel.runner.tools`, else that list; name any
extra tool the brief needs (`WebFetch`, an MCP tool, `Agent` for a brief that runs `/sdlc` or
dispatches subagents), or pass `--tools default` for a runner that needs MCP servers (neither
flag is then passed). It is recorded at `start` and kept until a `resume --tools` changes it;
changing it mid-session costs one cache miss. A runner recorded before the lean set has none and keeps every tool; it warns on each
`resume`, and `resume --fresh --tools <set>` moves it at no cache cost. When the installed claude
lacks `--strict-mcp-config`, neither flag is passed (`--tools` alone starts larger).

**Why the prompt is on stdin.** `--tools` and `--allowed-tools` take several values, so a
prompt after them is read as one more tool name; and with nothing on stdin `claude -p` waits 3 s
("no stdin data received", seen on 10 runners).

**Not used, on purpose.** *Code Mode* (`CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1`, v2.1.323+,
https://code.claude.com/docs/en/code-mode) is the token-saving mode for interactive sessions;
its docs require an interactive terminal and say it does not work in background jobs, and a
`claude -p` call with it set had no `REPL` tool (2026-11-23), so it does not reach runners.
`--bare` (https://code.claude.com/docs/en/headless) skips hooks, plugins and CLAUDE.md
discovery but never reads OAuth or the keychain, so it fails on a subscription login: opt in
per runner with `--bare` (or `pipeline.parallel.runner.bare: true`) only with an
`ANTHROPIC_API_KEY`. A bare runner also loses the project's CLAUDE.md (where project rules live),
skills and auto memory, so pass the rules in its brief. It stays on for the runner's life.

**`--max-turns` defaults to 200.** Under the one-command-per-Bash-call rule every step is its
own turn: portal runners used 111-113 of a 120 cap. A lower number cuts a lane off mid-task;
bound cost with `--max-budget-usd` instead.

**Every call has a spend limit.** The per-call allowance is the `--max-budget-usd` given for
this runner, else `pipeline.parallel.runner.max_budget_usd` in `.claude/project.json`, else
**5**; hand-off turns get it too. A flag is recorded and kept for the runner. A call that hits
the limit exits 1.

*What the CLI flag caps is undocumented.* `claude --help` says only "Maximum dollar amount to
spend on API calls", and no live call has tested it on a resume; `total_cost_usd` on a resume
is the session's running total. So `runner.sh` passes the session's recorded spend (the highest
`session_cost_usd` seen for it; a result with no `total_cost_usd` records no cost) plus the
allowance. If the cap covers the session, each call gets exactly the allowance. If it covers
one call, the limit is looser (prior spend plus allowance) but finite. Passing the bare
allowance would risk refusing every resume of a session that had already spent it. The runner does not probe whether the lane managed
to commit; check `git log` in the lane when the call returns.

## The event stream (`events.v1.jsonl`)

`runner.sh`, `merge-queue.sh`, `lanes.sh` and `lease.sh` also append to
`.claude/parallel/events.v1.jsonl`: one JSON object per line, appended in one write. It is the
joinable record an exporter or dashboard reads. Writing it never fails the command; it is
skipped when no Python works. The older files above are unchanged.

Every line has `schema` (`opa.event/1`), `event_id`, `ts` (UTC), `type`, `lane_id`, `runner`
and `attempt` (the last three are null where they do not apply). `scripts/events.py` declares
every field of every type: a value that fails its check is written as null or `other`, and an
undeclared field is dropped. Values are enums, numbers, shas and short names. There is no
prompt, command, path or message text.

| `type` | Fields | `attempt` |
|---|---|---|
| `lane.opened`, `lane.closed` | `area` (the lane name up to its first `-`, `.` or `_`), `base_sha`; closed adds `forced` | null |
| `runner.call` | `mode` (fresh, resume), `resume_reason`, `model`, `num_turns`, `context_tokens`, `cost_delta_usd`, `is_error`, `rc`, `denials` | the runner's call number |
| `runner.denial` | `tool`, `shape` | that call's number |
| `review.verdict` | `round`, `verdict`, `reviewer_model` | the round |
| `queue.attempt` | see `merge-queue.md` | the lane's attempt number |
| `lease.taken`, `lease.released` | `resource` (`other` if it holds a `/`), `held_s`; released adds `expired`. A renewal writes nothing | null |
| `loop.tick` | `lanes_open`, `needs_operator` | null |

**`lane_id`** is made by `lanes.sh create` (`<name>.<8 hex>`, kept in the lane's git dir), so
two lanes that reuse a name stay apart. A lane made before this has its name as its id. A runner
takes it from `--lane <name>` (kept for the runner until a `--cwd` without `--lane`), else from
the lane worktree its `cwd` is in, on a detached HEAD too. When no lookup finds one (the lane
was removed, or is detached), the runner keeps the id it recorded for the same `cwd` and
`--lane`, and the queue takes the open lane of that name from the stream; else it is null.

**`cost_delta_usd`** is this call's cost, never the session's running total, so it can be summed.

**`resume_reason`** is null on `start`. On `resume` it is `--reason` (`review_fix`,
`tests_failed`, `denial`, `rotate`, `operator`, `other`; default `other`), also when `--fresh`
or rotation made the session fresh. A hand-off turn is `rotate`.

**`shape`** is the first that fits: `protected_path` (a write to `.claude/hooks/`,
`.claude/settings*.json`, `.claude/project.json`, an env file or `.git/`), `lanes_path_write`
(a write into a lane's `.claude/`), `redirect_or_heredoc`, `chained` (`&&`, `||`, `;`, a pipe,
`&`, several lines), `sed_inplace`, `git_commit`, `git_add`, `read_cmd`, `other`. Operators
inside quotes do not count. `denials.jsonl` keeps the verbatim input and stays on the machine.

### `report --json`

`schema` is `opa.report/1`: `since`, `source` (`events`, `legacy` or `mixed`), `days[]` (each
with `date`, a UTC day) and `totals`, with the same keys in both: `calls`, `cost_usd`,
`cost_fresh_usd`, `cost_resume_usd`, `calls_with_denial`, `denial_share`, `top_denial_shapes`
(up to five `{shape, count}`), `landings`, `landings_joined`, `joined_cost_usd`,
`cost_per_landing_usd`, `queue_attempts`, `tests_failed`, `tests_failed_rate`,
`tests_failed_resumes`, `flakes`. A rate with nothing to divide by is null. The older
`by_runner`, `by_task` and `total` keys are still there.

- A landing is charged the cost of every call with its `lane_id` since that lane's previous
  landing, including calls before `--since`. `cost_per_landing_usd` is `joined_cost_usd` over
  `landings_joined`; a landing with no runner cost counts in `landings` only. A call with no
  lane (a reviewer in the main folder) is in `cost_usd` and charged to no landing.
- `tests_failed` counts merge attempts that ended `tests-failed`, `tests-timeout` or `flake-limit`;
  `tests_failed_resumes` counts runner calls resumed for that reason. A several-branch landing
  is one attempt and `landings` counts each lane.
- Every call, denial and queue attempt in the per-runner files or `merge-queue.jsonl` that has
  no twin in the stream (same `ts` and runner; for the queue, `ts`, batch place and result)
  counts too, joined by lane name, with denial shapes worked out from `denials.jsonl`.
- Stream lines are checked again on read, field by field; a line whose `ts` or `type` does
  not pass is skipped.

## Project commit hooks see the lane as the project root

A project hook keyed on `CLAUDE_PROJECT_DIR` (a `PreToolUse` commit gate, a script that
`cd`s there) runs with the **lane's folder as the project root**, because the runner's `cwd` is
the lane. A hook that assumed the main checkout (a path relative to it, a lookup of files only
the main folder has) then breaks or gates the wrong tree; one such bug was fixed in the bdt
repo (commit e121ccc). Before dispatching a wave, **make one test commit in one lane** and see
the hook pass, then reset that commit in the lane (`git reset` is yours, never a writer's). Do
it once per project per hook change, not per lane.

## Context measurement and rotation

The JSON result carries `session_id`, `total_cost_usd`, `permission_denials[]`, `result`, and
`usage`. `usage` sums every model call in the task, which overstates the live context, so the
runner reads the **last** entry of `usage.iterations[]` (input + cache-read + cache-creation +
output tokens): that is what the next turn starts from. When it reaches `rotate_at` (default
180000 from `--rotate-at`, else `pipeline.parallel.runner.rotate_at`; 150000-250000
recommended, a warning outside it), the next `resume`:

1. resumes the old session once with a hand-off prompt (format: `handoff-note.md`) and saves
   the reply as `handoff-<n>.md`;
2. starts a fresh session whose first prompt is that note followed by the new task;
3. records the new `session_id`; the old one stays in `sessions[]`.

**The threshold is set for cost, not headroom.** Every turn of a resumed session re-reads the
whole conversation. On the audited bdt run (220 calls, $129.70) a resumed turn that ended at
100-200k cost $0.016, one that ended above 200k $0.034; the 34 resumes past 200k were 19% of
spend, while the old 350k default fired once.

**Enforced on `resume`.** Unless the runner was given `--rotate-at`, the configured value
is a ceiling: a higher recorded `rotate_at` is lowered before the check. When no configured
value is found, a value that came from a config at `start` is kept (the resume may run where
that config is not visible); otherwise the ceiling is 180000. A runner recorded by an older
`runner.sh` has no recorded origin: it is lowered only when a `.claude/project.json` is
found, even if a flag set its value; pass `--rotate-at` again to keep it. The check runs between calls, so one long call can still end
above the threshold; the next `resume` then rotates.

`resume --fresh` rotates now, whatever the context. Use it for a fix-up after review on a runner
that has grown large: put the commit shas and the review text in the prompt, and the fresh
session gets the hand-off note plus exactly that. Small fix-ups below the threshold resume as
usual; the warm session already holds the lane.

## Re-use one warm runner across a series

A runner is not one task. When the next item is in the same area as the last (a numbered series:
nav steps, parity B1-B9), `resume` the runner that did the previous step with `--task <next>`
and a short prompt instead of starting a new runner with a cold brief: the files it read and the
rules it learned are already in its context. Start a new runner when the area changes, when the
lane changes (a runner's session belongs to its `cwd`), or when the runner is past `rotate_at`
anyway. Open the next lane, then move the runner there with a new `start` only if the work truly
needs a new worktree; otherwise keep the series on one lane and land per step.

## One long-lived reviewer

A one-off review agent per lane is an accepted variant (skill section 9). For a standing
verifier, run it as a named runner: one reviewer per wave,
`--model M` with M an Opus-tier model (the independent check, skill section 3), a read-only allowlist, resumed per lane with `--task <lane>` so it keeps the plan
and its earlier verdicts in context, and rotated like any runner:

```bash
bash scripts/runner.sh start reviewer --cwd <main folder> --model M --task <first lane> \
  --tools Read,Glob,Grep,Bash \
  --allowed-tools "Read,Glob,Grep,Bash(git diff:*),Bash(git log:*),Bash(git show:*)" \
  --prompt-file .claude/parallel/briefs/reviewer.md
bash scripts/runner.sh resume reviewer --task <next lane> --prompt "Review lane/<next>: <base>..<tip>"
```

Fill `.claude/parallel/briefs/reviewer.md` from `verifier-brief.md`. The allowlist above
reads diffs only. Add `Bash(bash scripts/lanes.sh verify:*)` and the lane's test command
when the verifier runs the scope check and the tests itself (skill section 9); otherwise
run both yourself and paste the results into its prompt.

Its verdict goes back to the writer that owns the lane (skill section 9); the reviewer never
fixes. An interactive peer session the human watches, fed by cross-session messages, is the
alternative when live visibility matters more than the flat-file record.

## Permissions: give an allowlist, escalate every denial

A headless runner cannot answer a permission prompt. So `start` refuses without an allowlist,
and the default mode denies everything not on the list. Scope Bash entries narrowly
(`Bash(npm test:*)`, not `Bash`), and leave out anything the project reserves for a human:
database writes, deploys, pushes.

**One project default.** Put the list every lane needs in
`pipeline.parallel.runner.allowed_tools` (a string or a list) in `.claude/project.json`.
`start` without `--allowed-tools` uses it; `--allowed-tools +X,Y` appends to it (or to the
runner's current list on `resume`); a plain `--allowed-tools` replaces it. The list in force is
written on every `events.jsonl` line, so a denial can always be tied to the list it hit.

**Dead patterns are refused.** `:*` matches a prefix followed by a word boundary, so a prefix
ending in `/` matches no command: `Bash(node research/tools/:*)` denied
`node research/tools/guard.test.js`. `start` and `resume` exit 2 on such an entry and
name it. List each command exactly (`Bash(node research/tools/guard.test.js)`), or drop the
colon (`Bash(node research/tools/*)`).

**Write the allowlist and the brief together.** A `Bash(<prefix>:*)` rule matches one command
that starts with that prefix. A chained call (`cd engine && uv sync | tail -3; uv run pytest`)
matches none, so in the first trial every Bash call was denied. The brief forbids `cd`, `&&`,
`;`, pipes and redirection, and has each tool take its directory as a flag; the allowlist then
names exactly those commands. A set that fits a Python + Node repo with `engine/` and
`portal/` subfolders:

```text
Read,Edit,Write,Glob,Grep,
Bash(uv run --directory engine pytest:*),
Bash(uv sync --directory engine --locked:*),
Bash(npm --prefix portal test:*),
Bash(npm --prefix portal run lint:*),
Bash(npm --prefix portal run typecheck:*),
Bash(git status:*),Bash(git diff:*),Bash(git log:*),
Bash(git add:*),Bash(git commit:*),
Bash(bash scripts/lease.sh:*)
```

(One line, comma-separated, when passed to `--allowed-tools`.) Leave out `git push`, `git
reset`, `git checkout`, `git rebase` and anything that writes outside the worktree. If a step
needs a command that is not on the list, the runner reports it as a denial and you decide;
widening to `Bash(uv run:*)` or `Bash` to make denials stop hides the question from the human.

When the result has `permission_denials`, the runner prints one `DENIED: <tool> <input>` line
each, appends them to `denials.jsonl`, and exits 3. Then:

- take the denial to the human (escalation chain in the skill, section 13) with what the runner
  was trying to do;
- if the human approves, either widen this runner's allowlist (`resume ... --allowed-tools`) or
  do the action yourself where the human can see it. For a protected path (project hooks, the
  network guard, the runner allowlist, the commit gate, env files) that needs the human's
  approval of the exact diff, recorded in the decision log (skill section 13); a hook edit is
  allowed on no other terms;
- **never** give the denied action to another runner or subagent to do instead. That turns a
  refusal into a workaround, and the human never sees the question.

## Scheduled runs

An in-session cron tick (`CronCreate`) dies when its session exits, so it cannot carry an unattended
loop. Put `bash scripts/loop-runner.sh --lane` in the operator's own crontab instead;
`bash scripts/loop-runner.sh cron-line` prints the line and installs nothing. Each run takes the
`orchestrator` lease, then per `TASKS.md` row opens a lane, starts a fresh runner (`loop-<slug>-<n>`)
that runs `/sdlc` and commits on its own lane branch, lands it with `merge-queue.sh` and removes the
lane. Nothing is pushed.

An interactive orchestrator takes the same lease (`lease.sh acquire orchestrator --holder <you>`)
while it starts or lands lanes, so a cron run exits 0 instead of racing it. Check the loop with
`lanes.sh doctor` (the `loop` line) and the `Loop:` line of `/sdlc-status`. Config, failure counts
and the morning review: `docs/LOOP-HYGIENE.md` in the plugin repo.

A model-driven orchestrator tick (look, review, land, start the next lane, refill the queue) has a
prompt template, `references/tick-prompt.md`. `bash scripts/loop-runner.sh init-tick` copies it to
`.claude/tick.md` and writes an empty `.claude/parallel/queue.md`; it refuses when either exists.
Edit the copy for your repo, then run it with `bash scripts/tick.sh run`; `bash scripts/tick.sh
cron-lines` prints the hourly crontab line. `tick.sh` adds an off switch (`tick.sh pause`), a lock and
exit-triggered kicks around the same `runner.sh start tick-<time>` call: see `references/autonomous-loop.md`.
The tick takes the `orchestrator` lease first and stands aside when it is held.

## Exit codes

0 ok · 1 the call failed or returned an error (see `last-stderr.txt`) · 2 usage · 3 denials
(takes precedence over 1: a call that was denied and also failed exits 3). The same code is in
`verdict.json`, so a caller that piped the output can still read it.

## Background subagent or runner?

A background subagent (`isolation: "worktree"`) is simpler and its permission prompts reach
you, but it lives inside your session. Use a runner when the work is longer than a sitting,
must survive your session ending, or needs its own model, allowlist or budget.
