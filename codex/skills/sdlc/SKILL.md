---
name: sdlc
description: >
  Run the full SDLC pipeline on a plan file, task id, task range (e.g. "1-5"),
  or an ad-hoc description: sanity-check -> implement -> evals -> fix ->
  validate -> flow trace, then hand off the validated changes. No git writes unless
  you pass --commit: one local commit, never a push, branch or PR. Codex overlay of the canonical skill --
  every stage runs inline (sequential, no parallel sub-agents).
metadata:
  brainstorm-toolkit-applies-to: codex
---

# sdlc (Codex Edition — Sequential)

Sequential Codex edition — every stage runs inline rather than as a parallel dispatch. Same
stages, same shared templates, same terminal action: **no git writes unless you pass `--commit`
(or set `pipeline.handoff.commit`); even then one local commit, never a push** — by default it hands
you a validated tree to commit.

**Model-tier cap** (`models.cap` in `project.json`, a ceiling only, absent = none; per-role keys `models.<role>` set each tier — see `skills/sdlc/templates/models.md`) is honored wherever sub-agents are dispatched. **The cap is advisory on this runtime** (why: *Runtime regimes* in `models.md`) — set your session model to the cap tier for the savings.

> **`skills/sdlc/templates/*` paths below are real, installed files on this runtime.**
> `setup.sh` ships that shared template tree alongside the skills and rewrites the citation
> prefix, so open the templates the stages name rather than relying on anything inlined here.

Every sub-agent dispatch in the templates below runs **inline in this session** on this
runtime. Keep the discipline the dispatch enforced: report only the structured summary,
never paste raw tool or runner output into your context.

## When to use

| Skill | Input | Terminal action |
|---|---|---|
| `/task <description>` | ad-hoc ask | TDD red-green → commit only if you ask |
| `/sdlc <plan \| task-id \| range \| desc>` | plan, task(s), or ask | full pipeline → validated changes left for you to commit (or one local commit under `--commit`) |

For a single small fix with no plan behind it, prefer `/task`: the full pipeline costs more than it buys there.

Stage bodies live once in the shared `skills/sdlc/templates/` tree; this overlay
adds no new templates and no new schema beyond `run.json.pipeline = "sdlc"`
and a `handoff.json` sidecar at Stage 6.

## Prerequisites

- You are on the branch the changes should land on. This skill never switches
  branches and never pushes; it commits only under `--commit`.
- `.claude/project.json` optional. The eval stage and Stage 5's plan check +
  flow trace skip silently when their config or a plan target is absent.

## Output verbosity (default: quiet)

**Read `skills/sdlc/templates/output-verbosity.md` now.** Same contract as every runtime:
one line per stage, one summary table at the end, no intermediate narration. Always printed
regardless of verbosity — the per-dispatch `model:` line, gate verdicts, PAUSE blocks, the
`Next:` seam line, and warnings.

## Operator questions

Unless `pipeline.question_advisor.enabled` is `false`, **read `skills/sdlc/templates/operator-gate.md`
now** and run it before asking the operator anything; the advisor pass runs inline here (no
sub-agent seam, no hook), so this protocol is the whole control. When it is `false`, never open it.
**Inline advisor (no sub-agent here):** do its job yourself. Check each draft against `DECISIONS.md`, open `HUMAN.md` entries, ticked `TASKS.md` rows and any `measure_first` result; drop the answered ones, rewrite the rest in plain words with your recommendation first, at most 4. Then pipe the final list (JSON) to `bash scripts/question-advice.sh approve` and ask only those, unchanged.

## Stage 0 — Resolve input

- **Plan file** (path ending `.md` that exists) → use as the plan, like `/sdlc`.
  **Look up this plan's `TASKS.md` rows by calling `scripts/close-tasks.sh rows --plan
  <slug> --plan-file <path>`** — compute `<slug>` here with the **Derive `slug`** rule below
  (basename minus extension, minus a leading `brainstorm-`/`team-brainstorm-`/`pbi-NNN-`/
  `task-NNN-` prefix), not the raw basename: `/brainstorm` tags rows with the *stripped* slug
  (`_plan: add-orders_`, never `_plan: brainstorm-add-orders_`), so the raw basename used to
  match zero rows even when correctly-tagged rows were open — never `reconcile |
  grep <slug>`: `reconcile` only reports drift against *existing* pipeline envelopes, so on
  a first run for this plan it returns zero rows even though correctly-tagged rows are open
  (a live miss on 2026-09-20). `rows` matches the `_plan: <slug>_` marker `/brainstorm`
  appends, falling back to a legacy path-substring match for untagged rows. **Do not mark
  them `[~]` yet** — the **Scope gate** below (after `parse.json`) decides which rows are in
  scope this run and marks only those. Stage 6's close-out flips taken rows via
  `scripts/close-tasks.sh`. Without this lookup the close-out has nothing to resolve and
  closes nothing. A `rows` call returning no
  `matched[]` updates no `TASKS.md` — expected, not a miss.
**If `.claude/project.json` is absent while `project.json.example` is present, warn once
here** — every gated setting (`models.cap`, `pipeline.*`, test commands) is silently inert
and the run reports `cap: none`.

Then, if `.claude/project.json` exists, run `bash scripts/migrate-project-json.sh check` (path
resolution as for the other toolkit scripts) and print one warning line per move: `<old> is
ignored — rename to <new>; run bash scripts/migrate-project-json.sh apply`, and per conflict a
line saying both keys are set and `<new>` wins. Never apply from `/sdlc`; continue either way.

- **Task id** (`task-NNN` or a row number) → read that row + linked task file;
  its `parent_plan:` becomes the Stage 5 plan target.
- **Task range** (`N-M`, `task-N..task-M`, `tasks N-M`) → resolve every
  `Active / Pending` row in range; execute as a batch (changes accumulate in the
  working tree — see Stage 6 range semantics; this skill commits only under `--commit`, once for the range). Record
  the resolved ids in `run.json.data.task_range`. **Skip a `_manual_` row** —
  leave it `Active / Pending` and report it, never execute it.
- **Ad-hoc description** → create a new row + task file via `/task`'s procedure,
  which already writes `.claude/pipeline/task-<N>-<slug>/run.json` at
  `in_progress`. **Reuse that `task-<N>-<slug>` as this run's slug** — one
  envelope, not two, the same rule `queue-mode.md` applies to a row with a
  linked task file — rather than deriving a second slug from the description
  text, which orphans the `/task`-written envelope `in_progress` forever.
  **Adopting this envelope means `/sdlc` owns it**: set `run.json.pipeline: "sdlc"`
  (not `"task"`) and record the additive `data.adopted_from: "task"`
  (`state-schema.md`). No plan, so Stage 5's plan check self-skips.

**Task-id / range / ad-hoc runs have no `_plan:` key** — that tag exists only on plan-file
rows — so Stage 6 cannot close them by key. **Persist the resolved row id(s) at Stage 0**
into `run.json.data.tasks.resolved[]`, one entry per row, each a substring unique to that
row (its linked `plans/tasks/task-N-<slug>.md` path is the natural choice). Stage 6 closes
exactly those entries via `scripts/close-tasks.sh close --scope resolved --ids-file`, never
a fuzzy match. Skip this and the row is marked `[~]` here and never closed — the same
close-out failure the plan-file scan above exists to prevent.
- **`--queue [N]`** → resolve this flag first; on any other input skip without opening the
  template. When it *is* `--queue`, **read `skills/sdlc/templates/queue-mode.md` now** and run
  it (selection, per-item slug, stop conditions, re-scan, park protocol and its mandatory
  sentinel). Codex's `PostCompact` reseed hook (`.codex/hooks.json`) keeps
  auto-compaction lossless for a long loop; escalations in `docs/LOOP-HYGIENE.md` (plugin repo).

Mark resolved rows `[~]` (never under `writer: "orchestrator"`) — task id / range / ad-hoc / `--queue` mark immediately; a plan-file
run marks only the rows the **Scope gate** below takes, once `parse.json` exists to size them.
Derive `slug`: the plan filename minus its extension, minus a leading
`brainstorm-` / `team-brainstorm-` / `pbi-NNN-` / `task-NNN-` prefix, lowercased, every character
outside `[a-z0-9-]` replaced with `-`, runs collapsed, ends trimmed; it must match
`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$` or the run stops with a clear error (maintainer record:
`docs/CONVENTIONS.md`). Capture
`base_commit = git rev-parse HEAD` and initialize `.claude/pipeline/<slug>/` with the
canonical `run.json` (schema: `skills/sdlc/templates/state-schema.md`) — `pipeline: "sdlc"`,
`base_commit`, `status: "in_progress"`, **and the
computed required fields that get dropped otherwise (DQ6):**
`plan_hash: "sha256:$( (sha256sum <plan> 2>/dev/null || shasum -a 256 <plan>) | cut -d' ' -f1)"`, `started_at` = `updated_at`
= `"$(date -u +%Y-%m-%dT%H:%M:%SZ)"`. Omitting them breaks `--resume` + staleness detection.

**Dirty-at-start snapshot (envelope creation only, never on `--resume`).** Right after `base_commit`, record
`run.json.data.dirty_at_start` and `data.live_envelopes` (`skills/sdlc/templates/state-schema.md`): the output of
`git status --porcelain -z --untracked-files=all` minus `.claude/pipeline/` (a rename's new path, old path too) as
`{path: <git hash-object of the file, or "deleted">}`, so another session's uncommitted files stay out of this run's
hand-off and review scope. `live_envelopes` is informational only; nothing gates on it.

**Report-rows mode (`pipeline.tasks.writer`, default `"self"`).** Record it in `run.json.data.tasks.writer`. Under
`"orchestrator"` this run never edits `TASKS.md`: mark no row `[~]` in any case, have the scope gate record the taken
rows' unique substrings in `data.tasks.resolved[]` instead, create no row for an ad-hoc description (its would-be row
goes to `tasks_report.add`), and stop `--queue` with one line (`--queue needs TASKS.md writes; set
pipeline.tasks.writer to "self"`). Stage 6 reports the rows instead
(`skills/sdlc/templates/stage-6-handoff.md`).

**Independence pre-check (before any spend).** If the review stage resolves ON
(`pipeline.review_fix.enabled: true`; `--no-review` always wins OFF), compute whether `models.code_review` collides with the implementer's effective tier per
`skills/sdlc/templates/models.md` "Independence" — **do not open
`skills/sdlc/templates/stage-5.7-review-fix.md` for this**, it is opt-in and a default run must
never load it. On a collision, print the same degraded line Stage 5.7 emits before dispatching
now, before Stage 1.5 spends a token, rather than only surfacing it once Stage 5.7 runs.

**Then parse the plan.** Read the resolved plan/task file(s) fully and extract the feature
name, the implementation steps (numbered lists with file paths, or checkbox rows), the files to
create or modify, the acceptance criteria ("expected"/"should"/"must"/"verify" language) and
cross-module touchpoints; when present, the `### Premises`, `### Baseline & exit measurement`
and `### Pins and forward behaviour` sections. **Write `stage-outputs/parse.json`** with
`data.feature_name`, `data.files_to_change`, `data.implementation_step_count`,
`data.acceptance_criteria_count`, `data.premises[]`, `data.baseline` (string or null) and
`data.pins[]` (`{kind: "pin"|"forward", text}`; empty/null when absent), and append `parse` to `run.json.stages_completed` — Stage 2's gate reads it and cannot run without it.

**Scope gate (plan-file runs only).** Immediately after `parse.json` is written, decide how
much of this plan to take this run — skip for task-id / range / ad-hoc / `--queue` inputs
(already bounded) and for `--no-scope-gate` (whole-plan execution; under `pipeline.tasks.writer: "orchestrator"` record every open
row's unique substring from the `close-tasks.sh rows` result in `data.tasks.resolved[]` yourself, since the gate never runs). **Read
`skills/sdlc/templates/scope-gate.md` now** and follow it: it sizes the plan, prefers the
plan's own phase boundaries, handles a plan with zero rows and `_manual_`-only phases, runs a
warn-only reconcile check before taking, records `run.json.data.scope_gate` (accumulating
`taken_phases` across re-runs), and prints the verdict line.

**Bug rows.** If any taken or resolved row carries `_bug_` in its trailer (the `bug` field from `close-tasks.sh rows`; for a task-id, range or queue item, the row itself), **read `skills/sdlc/templates/bug-triage.md` now**; otherwise never open it.

**Skill-repo detection** (automatic): if `.claude-plugin/marketplace.json` exists at repo root,
switch to **Skill-repo mode** below for the rest of the run. **Vendored-skill guard:** if it is
absent but the plan's changed files target `.claude/skills/**`, `.github/skills/**` or
`.agents/skills/**`, **stop and report** — those edits belong upstream in the canonical toolkit
repo, not in a consumer's pipeline.


**`--resume`:** if `--resume` was passed, **read `skills/sdlc/templates/resumption.md` now**
and follow it instead of re-initializing — reject on a `plan_hash` mismatch, reconcile
`stages_completed` as a union with on-disk sidecars, skip stages whose sidecar shows
`status: "pass"`, and resume at the first non-passing one; error if there's no prior run.

**Continuity detection** (prompt, never auto) — the shared scan in
`skills/sdlc/templates/envelope-staleness.md`, same logic as `/sdlc`: **skip
entirely on the `main_branch`** (merges make every run an ancestor there — pure
noise). On a feature branch, take only the **single most-recently-updated** run
whose `base_commit` is an ancestor of HEAD, and prompt **only** if it's
non-terminal OR complete with HEAD advanced past its recorded `base_commit`
(a follow-up landed outside the pipeline). One prompt at most, or none.

**Tier line:** print one `tiers:` line, so a wrong tier shows before any work: `tiers: implement=<t> sanity=<t|mixed> fix=<t> validate=<t> test_runner=<t> (cap: <cap|none>) · review=<tier|off> (Axis 2, never capped) (advisory on this runtime)`. Resolve each per `skills/sdlc/templates/models.md`, with its role keys; collapse `sanity` to one value or `mixed`; `review=off` unless `pipeline.review_fix.enabled`.

## Stage 1.5 — Sanity check

**Read `skills/sdlc/templates/stage-1.5-sanity-check.md` now** and run it inline (sequential
pre-flight — no parallel focus agents on this runtime). Not gated, not optional. For a range,
run once over the combined set. Stop and report on a real blocker. `agents.sanity_focuses`
selects which checks run (default all three). Built-in per-focus defaults are `paths: haiku`,
`completeness: sonnet`, `gotchas: sonnet` (`models.sanity` overrides via a string or a
per-focus map) — on this runtime `models.sanity` is advisory like every tier, so set your
session model instead.

## Stage 2 — Implement

**Runtime note — why there is no delegation rule here.** The canonical `/sdlc` forbids the
orchestrator from calling Write/Edit during Stage 2, because on Claude the implement work
belongs in a sub-agent whose context is discarded. **This runtime has no sub-agent seam**, so
that rule cannot apply: you *are* the implementer and you must write the files. The cost it
guards against is real here too, though, and the mitigation is different — keep the session
short and hand off at stage boundaries (`docs/LOOP-HYGIENE.md`), because every file you write
stays in your context for the rest of the run.

**`stage-2a-decompose.md` / `stage-2b-dispatch.md` / `stage-2c-converge.md` — not applicable on
this runtime.** They exist only to fan Stage 2 out across parallel sub-agents; with no
sub-agent seam here there is nothing to fan out to. Always take the single-agent path below,
regardless of plan size.

**Read `skills/sdlc/templates/stage-2-implement.md` now**, before writing any files, then run
`/sdlc` Stage 2 inline, including its **auto-gate** (**read `skills/sdlc/templates/stage-2-gate.md`
now** — it computes `surfaces_touched` via `skills/sdlc/templates/changed-files-gate.md` and
records the decision for `implement.json`'s summary even though the route it can pick on this
runtime is always single-agent), preceded by **live-code grounding**.
**State write:** after implementing, write `stage-outputs/implement.json` yourself (applying the `files_changed` rule in
`state-schema.md` `implement`, to the paths you edited) and append
`implement` to `run.json.stages_completed`.

**Live-code grounding** — **read `skills/sdlc/templates/convention-grounding.md` now** and follow it before writing any file. Scope the recon to the feature's target area, never the whole repo.

## Stage 3 — Generate evals

**Skip silently if no `eval.runner` is configured** — record
`data.skipped_reason: "no eval.runner"`, append `generate-evals` to `run.json.stages_skipped`
(`data.skip_reasons.generate-evals: "no eval.runner"`) and move on. Otherwise **read
`skills/sdlc/templates/stage-3-evals.md` now** and run it inline.

## Shared fix loop

At the first gate failure, **read `skills/sdlc/templates/fix-loop.md` now**: fix only the named
failures (no refactor), re-run the gate, 3 iterations max, then emit its PAUSE block and set
`run.json.status = "paused"`. From round 2, hand the fix agent the earlier rounds' report paths and
failure signatures ("do not repeat an approach listed there"); if a round's failure set (test id + first
error line) equals the previous round's, stop at once, record `no-progress`, and pause. Round 0 is the
gate's failure before any fix and counts in the comparison. Stage 5.7/5.8 has its own separate budget.

**`pipeline.fix_loop.escalate_last` on this runtime.** There is no sub-agent seam to escalate —
every fix attempt already runs inline in your session model, so a `true` value does not raise
the last iteration's tier here. Raising `models.cap` doesn't help either — there is no sub-agent
dispatch on this runtime to raise. Instead,
add one line to the PAUSE block: `Escalate: switch your session model to opus, then re-run with
--resume`.

## Stage 5 — Validate (one stage)

**Read `skills/sdlc/templates/stage-5-validate.md` now** and run it. Two runtime deltas: there
is no `test-runner` sub-agent here, so run the configured suites yourself and report only the
structured `{name, file, expected, actual}` per failure — never paste raw runner output into
your context; and the plan check runs as one inline pass rather than a dispatch.

**Long suites.** Run a suite that may exceed the tool's time limit to completion (a background run if the tool offers one);
never report a tool timeout as a result. A `deferred` layer in `stage-5-validate.md` does not occur here.

Everything else is identical, including the rule that matters most here: **the flow axis gates
only when witnessed.** With no test evidence from step 1, flow findings are advisory — they
cannot fail the stage or open the fix loop. The requirements axis gates either way.

Add one advisory section to the plan check: flows this diff changes that the plan does not
mention (a branch nothing reaches, a second path bypassing the new one, an ordering hazard, a
double write), each with a `file:line`. Record them as `data.flow_unplanned[]`; they never gate
and never enter the fix loop.

## Stages 5.7 / 5.8 — Adversarial review + fix loop

**Opt-in, permanently OFF by default.** Activates only on an explicit
`pipeline.review_fix.enabled: true`; `--no-review` always wins OFF. An
absent or `enabled: false` block means OFF.

Resolve that gate **before** opening anything. When it is OFF, append `review` to
`run.json.stages_skipped` (reason in `data.skip_reasons.review`) and go to Stage 6 — do not load the template. When it is ON, **read
`skills/sdlc/templates/stage-5.7-review-fix.md` now** and run it with each lens as a sequential
inline pass instead of a parallel dispatch. Everything else — lens selection, the reviewer-model
axis, the verify pass, the circuit breaker, the `auto_fixable` rubric, the fix-loop modes and
budget, the oscillation guard — is the same, including the sidecar shapes at the end of that file.

## Stage 5.9 — Cleanup pass

**Opt-in, OFF by default** (`pipeline.cleanup.enabled: true` / `--cleanup`; `--no-cleanup` wins
OFF; auto-off if Stage 5 isn't green, `implement` skipped, or no code surface touched — append
`cleanup` to `stages_skipped`, reason in `data.skip_reasons.cleanup`). Else **read `skills/sdlc/templates/stage-5.9-cleanup.md` now**.

## Stage 6 — Hand off (no git writes unless `--commit`)

Run the full pipeline, then **stop at the edge of git**. Do NOT run `git add`, `git commit`,
`git checkout -b`, `git push`, `gh pr create`, or `/review` — leave the working tree exactly
as the pipeline produced it — except the one commit step below. You review and commit.

**Commit step — opt-in, OFF by default.** ON only via `pipeline.handoff.commit: true` or
`--commit`; `--no-commit` always wins OFF. It runs only when Stage 5 is green, no HIGH finding from
Stage 5.7 is unresolved when review ran, and `pipeline.tasks.writer` is not `"orchestrator"`
(there the lane runner commits). When OFF or gated out, print one `commit: skipped (<reason>)`
line. It is the last step of the Stage 6 template, which carries what it stages and refuses.

**Read `skills/sdlc/templates/stage-6-handoff.md` now** and run it inline (no sub-agent seam
on this runtime — the secret scan and the gotcha capture protocol both run in-session; gotcha's
canonical skill is `skills/gotcha/SKILL.md`, installed here at `.agents/skills/gotcha/SKILL.md`).
It carries the diff report and suggested commit message, the `TASKS.md` close-out and re-entry
rows, the terminal state write, and the opt-in commit step.
The action-items reassess step, when it fires, also runs inline — no sub-agent.

## Stage 7 — Report

**Stage table.** Print one table: each stage as `ran` (in `stages_completed`) or `skipped: <reason>` (from `data.skip_reasons`). No degrade check on this runtime — it implements inline by design.

Summarize: branch the changes sit on, files changed, suggested
commit message (one line), eval pass/fail, test-check summary, the Stage 5 plan check —
requirements verdict plus the flow trace and whether it was witnessed or
advisory (or "skipped — no plan target") — and anything left open. **Always print
`tasks: N closed, M moved (K matched)`** from Stage 6's `handoff.json` `data.tasks`,
including `tasks: 0 closed (0 matched)` when nothing matched — that line is what turns a
silent close-out miss into a visible one; when `unmatched` is non-empty add
`(U unmatched — see /sdlc-status --reconcile)`. Under `writer: "orchestrator"` print `tasks: reported to orchestrator (N close, M add) — /sdlc-status --reconcile shows these rows open until applied` instead. List `data.shared` paths apart as `shared (stage by hunk)`. When `review.json.data.independence ==
"degraded"`, add the line `independence: degraded — findings surfaced only, never auto-fixed`
(wording: `skills/sdlc/templates/stage-5.7-review-fix.md` "Independence enforcement"). When Stage 6
wrote `data.waves`, add `waves: now N across L lane(s), next M` from its `summary` (`now`, `lanes`,
`next`) and one warning line per `overlaps[]` entry; omit both when it did not. If the
delivered diff departs from the plan (a step skipped, reordered, or solved differently), say where and why in
one line each — the `plan-conformance-validator`'s partial/missing rows are the source. Check `coauthor_trailer` in `.claude/project.json`: unless it is literally `true`, the suggested
commit message contains no `Co-Authored-By` (or other attribution) line — strip one if present. Print the commit
outcome: the commit sha and "not pushed — the push is yours", or "nothing was committed — the next
move is yours".

## Skill-repo mode (auto-detected)

Active when `.claude-plugin/marketplace.json` exists at repo root. A skill repo has no test
surface, so three stages change; every other stage runs unmodified.

| Stage | Skill-repo behavior |
|---|---|
| Stage 3 — Generate evals | **skip** — append `generate-evals` to `run.json.stages_skipped`, `data.skip_reasons.generate-evals: "skill repo, no test surface"` |
| Stage 5 — Validate | **substitute the test half only** with `skills/sdlc/templates/stage-5-skill-repo.md` (validator, marketplace registration, template-reference resolution, setup.sh dry install; soft: line ceilings, README drift, overlay parity) — **the plan-vs-diff check stays on** whenever there is a plan target: requirements gate as normal, flow is advisory-only (no test evidence to witness it). Writes `validate.json` with `data.mode = "skill-repo"` |
| Stage 5.7 — Adversarial review | **adapt when enabled, never self-skip** — still opt-in/OFF-by-default per Stages 5.7/5.8 above; when it's ON, a docs-only diff is the code surface here |

## Safety rules

- **Stop on ambiguity** — unclear plan steps: pause and ask.
- **Stop on repeated failures** — a fix loop that exhausts its budget reports rather than grinding.
- **Don't fix pre-existing failures** — only what this run introduced; `preexisting[]` is reported, never gated on.
- **Autonomy overrides interactive output styles** — the explicit invocation wins; run autonomously.

## Gotchas

- **No git writes unless `--commit`.** Then one local commit; never a branch, push, PR, or
  `/review`. By default hands you a validated tree; you commit.
- **Stage 5's plan check runs whenever there's a plan to check.** It skips only
  when there is no plan target — not behind a frontmatter knob.
- **Don't fork the shared templates.** Stage bodies live once in
  `skills/sdlc/templates/`; edit the template, never copy it here.
- **Range accumulates in the tree** — all tasks' changes land together
  in the tree (one commit for the range under `--commit`); otherwise you slice the commits.
