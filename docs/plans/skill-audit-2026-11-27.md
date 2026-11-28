## Brainstorm Result: Skill audit by usage (opt-in extras, friction fixes, stage templates that load, `--grill`)

Written 2026-11-27 at `2f7f377` (v0.18.49). Evidence: 2,473 Claude Code transcripts, 126 on
Windows and 2,347 on WSL Ubuntu-24.04 (2,163 in bdt-rewrite), mined with two throwaway
scripts (method under Baseline), plus a read of about 440 user messages in the 14 interactive
sessions that launched a toolkit skill.

### Direction

The audit found that the toolkit's measured problem is not length. Most design-history prose
has already been moved into `docs/` (a marker grep finds one to five hits per file). The
problem is **prose that never loads**, plus seven skills nobody launches but every session
pays for. Chosen combination: conventional approaches 1 (prune by usage) and 3 (friction
fixes), plus one idea from the first-principles and constraint-removal wildcards: a hook loads
each `/sdlc` stage template when the stage starts, instead of a "**Read ... now**" line that
is skipped 72-96% of the time. Approach 2 (shrink the large `/sdlc` templates) is left out.
The inversion lens's point holds: a template nobody opens costs nothing, so cutting it saves
nothing. Making it load is what changes behaviour. Grill mode ships as a `--grill` flag on
`/brainstorm`, off by default.

Four parts, each shippable alone:

1. **Opt-in extras, and delete `/flowsim`.** `brainstorm-team`, `code-tour`, `docstring-sync`,
   `test-check`, `dead-code-review` and `plan-html` move to `extras/skills/`, a second plugin a
   default install skips. `/flowsim` is deleted (operator, 2026-11-28), because its idea already
   runs inside `/sdlc` Stage 5 as the flow trace (axis b of `plan-conformance-validator`). That
   stage is where it stays, and step 9b widens it. Together these take about 3.3k characters
   (44%) off the description listing that loads into every session. The layout and its wiring already exist on the unmerged branch
   `feat/extras-plugin-v2` (2a98dab, 2026-10-04): a second marketplace plugin sourced from
   `./extras`, `setup.sh --extras`, and a separate description budget recorded in DECISIONS.md.
   This plan ports that work instead of designing a new one.
2. **Stage templates that load.** A PostToolUse(Bash) hook. When a Bash call wrote
   `.claude/pipeline/<slug>/run.json` and its `stage` changed, the hook injects that stage's
   template body as `additionalContext` once. Every one of the 667 `run.json` writes in bdt went
   through Bash; none used Write or Edit. Off unless enabled.
3. **Friction fixes.** One printed line of every resolved tier at the start of a run. A
   stalled-run flag in `/sdlc-status`, read from the envelope's age. A paste-ready prompt as
   `/session-handoff`'s output.
4. **`/brainstorm --grill`.** A relentless round-based interview, adapted from Matt Pocock's
   MIT-licensed `grilling` skill. It runs until no decision is left open and the user confirms
   a shared understanding. The numbered `❓ Qn` / `➡️ recommendation` round format is adopted in
   every mode.

### Conventions & reuse

- Follow: a flag that gates a whole template, read only when it is set. `--vet` →
  `skills/brainstorm/templates/vet-modes.md` (`skills/brainstorm/SKILL.md:238-243`), and
  `--queue` → `queue-mode.md` (AGENTS.md "Two flags gate whole templates").
- Follow: an opt-in hook that does nothing until a `project.json` key is set, tested in
  `scripts/ci/test-hooks.sh`. Examples: `enforce-model-cap.sh` (`pipeline.enforce_cap`),
  `ask-gate.sh` (`pipeline.question_advisor.gate`), and the descriptions in `hooks/hooks.json`.
- Follow: a hook that sends context back to the model as `additionalContext` (`reseed-context.sh`,
  documented at `docs/LOOP-HYGIENE.md:43-44`). It is the only shipped hook that writes into the
  model's context, so copy its output shape.
- Reuse: `feat/extras-plugin-v2` (2a98dab). It has `extras/.claude-plugin/plugin.json`, a second
  `marketplace.json` entry with `source: ./extras`, and `setup.sh --extras`. It also has
  `setup-roundtrip.sh` cases (99 lines), the `validate_skills.py` registration and the
  `check_contracts.py` `extras-version-sync` and extras budget set (DECISIONS.md:187-191). The
  branch is 45 commits behind main, so port it by hand rather than rebasing.
- Reuse: the routing seam `setup.sh:184-208` (`applies_to_includes`) and the skill loop at
  `setup.sh:215-250`; `scripts/sync-global.sh:359-369` (every dir under `skills/`, with a
  `--skills` filter at :65).
- Reuse: `scripts/hooks/reseed-context.sh:170` for the `additionalContext` output, and
  `scripts/ci/test-hooks.sh:1440-1455` for its assertions.
- Reuse: the envelope `stage` field (`skills/sdlc/templates/state-schema.md:71`, `:149`) as the
  stage-entry signal, with the names in `docs/CONVENTIONS.md:72-86`. Envelopes are really
  written: bdt-rewrite's `.claude/pipeline/` holds 106 runs, all with `run.json`. Real `stage`
  values include non-canonical ones (`handoff`, `done`, `commit-pending`); the hook ignores any
  name it does not know.
- Reuse: the per-dispatch `model: <tier> (cap: <cap|none>)` line from
  `skills/sdlc/templates/models.md` ("Prose dispatch rule"). The new line summarises the same
  resolution once and changes no tier.
- New (justified): `scripts/hooks/stage-template.sh`. No existing hook watches envelope writes.
- New (justified): `skills/brainstorm/templates/grill.md`. Grilling is judgement, so it is prose
  and cannot be a script.

### Premises

- The flowsim idea is in the loop, not dead. `/sdlc` Stage 5 runs it as
  `plan-conformance-validator` axis (b). In bdt it ran in 13 of the 56 validates. It caught a
  real `MISSING` wiring step (task-31, fixed in fix loop 1) and a `MISMATCH` (freedom-process-retro).
  It was absent in 43, roughly 22 of which had a plan: about two in three skipped when they
  should have run. That matches the 11% open rate of `stage-5-validate.md`, which holds the
  dispatch. Phase 3 is therefore the fix for the flow trace.
- Seven skills had 0-1 launches in 2,473 sessions: brainstorm-team 0, code-tour 0,
  docstring-sync 0, flowsim 0, test-check 0, dead-code-review 0, plan-html 1 (mine.py, Skill
  tool uses plus `<command-name>` markers).
- Their descriptions total 3,354 characters (456+436+406+533+523+553+447). The 16 descriptions
  total about 7,600 by a naive parse, against the 7,500 limit in
  `scripts/ci/check_contracts.py:1181`; the check's own parse passes today.
- Of the 42 bdt sessions that launched `/sdlc`, these opened (or named in a dispatch prompt) a
  stage template: stage-1.5 14%, stage-2-gate 9%, stage-2-implement 9%, stage-5-validate 11%,
  fix-loop 4%, models.md 4%, scope-gate 4%. That is an upper bound. (mine2.py)
- Only soft references point at the seven: `/test-check` at `skills/task/SKILL.md:101` and
  `skills/sdlc/templates/fix-loop.md:96`; `/plan-html` at `skills/brainstorm/SKILL.md:295` and
  `skills/brainstorm/templates/step-8-handoff.md:35`; `/flowsim` at
  `skills/brainstorm/SKILL.md:211`; `/dead-code-review` at `skills/repo-health/SKILL.md:22` and
  `skills/sdlc/templates/stage-5.9-cleanup.md:43`. None of the seven is launched by another
  skill. The `test-runner` agent `/sdlc` dispatches is in `agents/` and stays.
- `skills/brainstorm/SKILL.md` body is 17,769 of 18,000 bytes, leaving 231. `sdlc` is 16,999,
  `session-handoff` 4,860, `sdlc-status` 7,521.
- User friction, verbatim, from the transcripts (session prefix):
  - tiers: "Should the test runner be pinned to haiku ... or is it already capped at haiku?"
    (2c812683); "project.json uses sonnet as implementation agent and opus for review, correct?"
    (2c812683);
  - hangs: "can't still be in validation - been 24 hours?" (2c812683);
  - handoff: "the session handoff should also include 'next steps, whats in flight' in a prompt
    format." (ea86e92c), "give a prompt for new session to read everything" (3be6c3e6);
  - hooks: "Any safeguards should be hooks, no?" (1d854381).
- The `grilling` mechanism (frontier, rounds, facts vs decisions, confirm before acting) is
  MIT-licensed (`gh api repos/mattpocock/skills --jq .license.spdx_id` → `MIT`). Step 1 of
  `/brainstorm` already carries about 70% of it.

### Baseline & exit measurement

| Measure | Command | Today | Exit |
|---|---|---|---|
| Descriptions in a default install | sum of `description` lengths over the skills a default `setup.sh --tools claude` installs | ~7,600 | ~4,250 |
| `/sdlc` stage-template open rate | mine2.py over bdt-rewrite sessions started after the hook is enabled there | 4-14% for the stage templates | 80% or more of runs that reach a stage receive its template (from the hook or by a read) |
| Contract checks | `python scripts/ci/check_contracts.py` | pass | pass |
| Hook suite | `bash scripts/ci/test-hooks.sh` | pass | pass, with the new cases |
| brainstorm body | body-size command from `check_contracts.py` | 17,769 | 18,000 or less |
| Flow trace coverage (Stage 5 axis b) | count bdt `stage-outputs/validate.json` files with a non-empty `data.flow` | 13 of 56 validates (about 8 of 30 that had a plan) | every validate of a run with a plan target |

Re-run the mining scripts: they are kept in `docs/plans/skill-audit-mining/` (Step 1). The open rate can only be measured after a real `/sdlc` run in bdt-rewrite with the
hook enabled. Record that number in DECISIONS.md when there is one; until then this part is
unverified.

### Pins and forward behaviour

- Pin: a default `setup.sh` install still installs the nine core skills and every agent - guarded by `scripts/ci/setup-roundtrip.sh`.
- Pin: `/brainstorm` without `--grill` keeps the Step 1 skip gate ("None of those true ... skip straight to Step 2").
- Pin: the stage-template hook is silent with the key unset - guarded by a new `test-hooks.sh` case.
- Pin: the description-budget check keeps its 7,500 / 600 limits.
- Forward: `setup.sh --extras` and the `brainstorm-toolkit-extras` plugin install the six; a default install no longer does. `/flowsim` is gone from both.
- Forward: `/session-handoff` ends with a fenced, paste-ready prompt.
- Forward: `/sdlc` prints one `tiers:` line at Stage 0 and changes no tier - guarded by the `tiers:` needle in `scripts/ci/check_contracts.py`.
- Pin: the per-dispatch `model: <role>=<tier> (cap: <cap|none>)` line in `skills/sdlc/templates/models.md` is unchanged.
- Forward: `/sdlc-status` flags an `in_progress` run whose `run.json` has not changed for 30 minutes or more.

### Implementation Steps

#### Phase 1 - opt-in extras

1. **Keep the mining scripts.** Copy the four throwaway scripts used for this audit into
   `docs/plans/skill-audit-mining/`:
   - `mine.py` and `mine2.py` from `C:\Users\Lance\AppData\Local\Temp\claude\2fb8368864b6da6b\e3470fd1-3d2a-4b07-8281-ec39980bed53\scratchpad`;
   - `claude_runjson.py` and `claude_flow.py` from `C:\Users\Lance\AppData\Local\Temp\`
     (rename them to `runjson_writers.py` and `flow_coverage.py`).

   If a source is gone, rewrite it from the method in Premises.
   - **README:** inputs, and how to run each on Windows and WSL. Invoke them as
     `bash scripts/py.sh <script>`, never a bare `python3` (GOTCHAS: the Windows Store stub),
     and pass real Windows or repo-relative paths, never Git Bash `/tmp`.
   - **Scripts:** open transcripts with `encoding='utf-8', errors='replace'`.
   - **Where:** they are maintainer tools, so they live under `docs/`, which is never shipped.
   Files: `docs/plans/skill-audit-mining/mine.py`, `docs/plans/skill-audit-mining/mine2.py`, `docs/plans/skill-audit-mining/README.md`
2. **Port the extras plugin from `feat/extras-plugin-v2`.** Take the branch's wiring:
   - `extras/.claude-plugin/plugin.json`;
   - the second `marketplace.json` entry (`source: ./extras`);
   - `setup.sh --extras`;
   - the `setup-roundtrip.sh` cases;
   - the `validate_skills.py` and `check_contracts.py` changes (`extras-version-sync`, and
     `extras/skills` measured as its own description set).

   Re-apply each to today's files; don't merge the branch. Leave the branch's two new skills
   (`red-check`, `dependency-vetting`) behind, and its `deps.cooldown_days` key with them.
   - **Every check that walks `skills/*` must also walk `extras/skills/*`:**
     - in `check_contracts.py`: citations, forbidden-phrases, collapsed-pairs,
       portable-frontmatter, portable-invocation, and the project.json key scan (so the eval
       keys `test-check` names don't read as unused);
     - `check_install_refs.py`.

     Measure only the description budget as its own set (7,500 / 600 for each set).
   - **Fix the hard-coded names of moved skills:**
     - the fan-out list in `scripts/validate_skills.py` (`brainstorm-team`,
       `dead-code-review`, `docstring-sync`): look in `extras/skills/` too;
     - the allow-list reasons in `scripts/ci/check_contracts.py` that cite `/test-check`;
     - the `plan-html` seed-sed comment in `setup.sh`;
     - the examples in the `check_install_refs.py` docstring.

     Then grep each moved skill's name across `scripts/` and read every hit.
   - **Overlays:** `setup.sh` finds an overlay by skill name under `copilot/skills/` and
     `codex/skills/`. Make an extras skill's overlay install only with `--extras`.
   - **AGENTS.md:** update the Layout block (add `extras/`), rule 4 (the 7,500 set total
     applies per set, core and extras) and "When adding a new skill" (core vs extras).
   - **DECISIONS.md:** add entries that the extras set holds the six audit skills, and that
     0.19.0 supersedes the claim at DECISIONS.md:194-197.
   Files: `extras/.claude-plugin/plugin.json`, `extras/skills/README.md`, `.claude-plugin/marketplace.json`, `setup.sh`, `scripts/ci/setup-roundtrip.sh`, `scripts/validate_skills.py`, `scripts/ci/check_contracts.py`, `scripts/ci/check_install_refs.py`, `AGENTS.md`, `DECISIONS.md`
3a. **Delete `/flowsim`.** Follow AGENTS.md "Renaming or deleting a skill". Never run a global
   substitution: grep, read every hit, and edit each by hand.
   - **Delete:** `skills/flowsim/`, and its row in `.claude-plugin/marketplace.json` `skills[]`.
   - **Re-word to "flow trace":** where shipped prose calls Stage 5's axis (b) "flowsim":
     `skills/sdlc/SKILL.md` (including its description, "... validate → flowsim"), the Copilot
     and Codex `sdlc` overlays, `stage-0-resolve.md`, `stage-5-validate.md`,
     `stage-6-handoff.md` (the gotcha trigger "test/eval/flowsim fix-loop"), `stage-7-report.md`
     and `state-schema.md:337-338` (delete the standalone `/flowsim` JSON line). Also
     `stage-5-validate.md:78` ("(the flowsim trace, inline)").
   - **Grep the bare word too:** `grep -rn flowsim`, not only `/flowsim` ("validate → flowsim",
     "eval/flowsim"). Leave `docs/PHASE-1-STATE-ENVELOPE.md` and `docs/gap-analysis/` alone:
     they are history, like `docs/archive/`.
   - **Cut `/flowsim`** from `skills/brainstorm/SKILL.md:211`, `copilot/skills/brainstorm/SKILL.md`,
     `skills/gotcha/SKILL.md`, `README.md`, `templates/CHEATSHEET.md.template` and
     `templates/AGENTS.md.template`.
   - **`docs/CONVENTIONS.md`:** mark the `flowsim` stage name (Stage 5.6, `:84`) retired and drop
     it from the single-token skill list (`:63`). Add a Migration-policy entry that keeps the old
     name: "/flowsim deleted; its trace is Stage 5 axis (b)".
   - **Maintainer docs:** update `docs/FLOW.md`, `docs/EVALS.md`, `docs/COST.md` and
     `docs/REVIEW-FIX-STAGE.md` where they describe today's pipeline. Leave `docs/archive/`, the
     eval results under `evals/skills/results/` and the old `.claude/pipeline/` envelopes alone:
     they are history.
   - **Then run AGENTS.md's two post-rename checks:** same command named twice in one sentence,
     and the invalidated fact (`grep -rn "/flowsim"` over shipped trees must print nothing).
     Consider a `forbidden-phrases.txt` row for `/flowsim` with `docs/CONVENTIONS.md` allowed.
   Files: `skills/flowsim/`, `.claude-plugin/marketplace.json`, `skills/sdlc/SKILL.md`, `copilot/skills/sdlc/SKILL.md`, `codex/skills/sdlc/SKILL.md`, `skills/sdlc/templates/stage-0-resolve.md`, `skills/sdlc/templates/stage-5-validate.md`, `skills/sdlc/templates/stage-6-handoff.md`, `skills/sdlc/templates/stage-7-report.md`, `skills/sdlc/templates/state-schema.md`, `skills/brainstorm/SKILL.md`, `copilot/skills/brainstorm/SKILL.md`, `skills/gotcha/SKILL.md`, `README.md`, `templates/CHEATSHEET.md.template`, `templates/AGENTS.md.template`, `docs/CONVENTIONS.md`, `docs/FLOW.md`, `docs/EVALS.md`, `docs/COST.md`, `docs/REVIEW-FIX-STAGE.md`, `scripts/ci/forbidden-phrases.txt`
3. **Move the six.** `git mv skills/<name> extras/skills/<name>` for each one, and move the
   Copilot overlays of `brainstorm-team` and `dead-code-review` with them. Then:
   - Update the core `marketplace.json` `skills[]` list.
   - Make `scripts/sync-global.sh` install core by default and extras only with `--extras`.
     Its `INSTALL.json` union with the earlier install (`:393-395`) must drop an extras skill
     when a later run installs without the flag.
   - Make `setup.sh` re-runs remove an extras skill that an earlier `--extras` run installed.
     No per-skill removal exists today (`setup.sh` only has `delete_if_exists` for legacy
     prompts), so add one and test it in `setup-roundtrip.sh`. The default install has nine
     skills; `--extras` has fifteen.
   Files: `extras/skills/*`, `copilot/skills/{brainstorm-team,dead-code-review}`, `.claude-plugin/marketplace.json`, `scripts/sync-global.sh`, `setup.sh`, `scripts/ci/setup-roundtrip.sh`
4. **Citations into extras.** `scripts/ci/check_install_refs.py:62-63` resolves every
   `skills/<name>/templates|references|scripts` path a core skill cites, so no core skill may
   cite a file inside an extras skill. Find any such citation and cut it, keeping only a
   `/command` mention. Plain `/plan-html` mentions are fine.
   Files: `scripts/ci/check_install_refs.py`
4b. **Evals for moved skills.** `evals/skills/cases/plan-html-render.json`,
   `evals/skills/cases/docstring-sync-legacy.json` and
   `evals/skills/cases/pending/docstring-sync-legacy-apply.json` launch skills that a default
   install no longer carries. Make `scripts/ci/skill-eval.py` install with `--extras` for a case
   that names an extras skill (a `"extras": true` field on the case), and keep
   `evals/skills/baseline.json`'s scores. Update `docs/EVALS.md`.
   Files: `scripts/ci/skill-eval.py`, `evals/skills/cases/plan-html-render.json`, `evals/skills/cases/docstring-sync-legacy.json`, `evals/skills/cases/pending/docstring-sync-legacy-apply.json`, `docs/EVALS.md`
5. **Re-word the soft references.**
   - `/task` step 4 and `fix-loop.md:96`: "the configured `test.unit`" (with "or `/test-check`
     if installed").
   - Step 8 of `/brainstorm`: offer `/plan-html` only when the skill is present.
   - The `/dead-code-review` mentions: keep, with "(extras)".
   - Mark extras in the README skills table, `templates/CHEATSHEET.md.template` and
     `templates/AGENTS.md.template:103` (its `/test-check` line).
   - Make the same edits in the overlays that exist: `copilot/skills/brainstorm`,
     `copilot/skills/sdlc` and `codex/skills/sdlc` (the two-leg rule). `task` has no overlay.
   Files: `skills/task/SKILL.md`, `skills/sdlc/templates/fix-loop.md`, `skills/brainstorm/SKILL.md`, `skills/brainstorm/templates/step-8-handoff.md`, `skills/repo-health/SKILL.md`, `skills/sdlc/templates/stage-5.9-cleanup.md`, `README.md`, `templates/CHEATSHEET.md.template`, `templates/AGENTS.md.template`, `copilot/skills/brainstorm/SKILL.md`, `copilot/skills/sdlc/SKILL.md`, `codex/skills/sdlc/SKILL.md`

#### Phase 2 - friction fixes

6. **A tier line at run start.** At Stage 0 of `/sdlc`, print one line with each resolved
   role. For example:
   `tiers: implement=sonnet sanity=sonnet fix=sonnet validate=sonnet test_runner=haiku (cap: none) · review=opus (Axis 2, never capped)`.
   Use the `models.md` role keys (`test_runner`, not `test-runner`). Collapse `sanity` (a per-focus map) to one value or `mixed`. Print `review` apart from the capped roles, since `models.cap` never lowers it.
   Print `review=off` unless `pipeline.review_fix.enabled` is set.
   `/task` resolves no tiers and dispatches no roles, so it gets no line. Its leg is dropped.
   - **Overlays:** the Copilot and Codex `sdlc` overlays print the same line at their own Stage 0,
     ending `(advisory on this runtime)`, matching their existing "cap is advisory" text.
   - **Guard:** add `tiers:` to `BODY_CRITICAL_NEEDLES` for `sdlc` in `scripts/ci/check_contracts.py`,
     so deleting the line fails CI. Its self-test covers it.
   Resolve them per `models.md`; change no tier. The line goes in the skill, not a template,
   because it must fire on runs that skip the template (premise 3). About 200 bytes in `sdlc`.
   Files: `skills/sdlc/SKILL.md`, `codex/skills/sdlc/SKILL.md`, `copilot/skills/sdlc/SKILL.md`, `scripts/ci/check_contracts.py`
7. **Stalled-run flag.** `/sdlc-status` prints `quiet <N>m` for each non-terminal envelope, from
   `run.json`'s `updated_at`, the field the shared scan in `envelope-staleness.md` already reads,
   so no file-mtime or `stat` portability question arises.
   - **Which runs:** only `in_progress` runs. A `paused` run waits on a person by design.
   - **The flag:** `STALLED?` at 30 minutes or more. It is a separate word from the existing 24-hour
     staleness note (`discipline.staleness_hours`), and both can show. Respect the
   scan's existing guards (skip on the main branch, silent when nothing changed), and add the field to its
   summary line `Pipeline: <slug> @ <stage> ...`. Like `lanes.sh list`'s `STALE`
   (60 minutes for lanes), nothing polls; it is read when someone asks. The envelope
   write is the heartbeat, so `/sdlc` does not change.
   Files: `skills/sdlc-status/SKILL.md`
8. **Handoff as a paste-ready prompt (Phase 2 step 8).** `/session-handoff` keeps its file and ends its
   reply with a fenced block of at most 8 lines, from a fixed template:
   `Read <path>. In flight: ... Next: ... First command: ...`.
   - **Slots:** filled only from the note's own "In flight right now" and "First steps for the
     next session" sections. `<path>` is the only variable: the note's `--out` path or its
     default.
   - **First command:** read-only (a status or read), never a git write.
   - **One home:** the template lives in `skills/session-handoff/references/prompt-template.md`,
     so Phase 6 step 18 can point `/sdlc-status --handoff` at the same file and swap `<path>`
     without a second copy.
   Files: `skills/session-handoff/SKILL.md`, `skills/session-handoff/references/prompt-template.md`

#### Phase 3 - stage templates that load

9. **`stage-template.sh`.** A PostToolUse(Bash) hook. It does nothing unless
   `pipeline.stage_templates: "inject"`, and it exits at once unless the Bash command contains
   both `.claude/pipeline/` and `run.json`.
   - **When it fires:** it reads every `in_progress` `run.json` there (a paused or failed run is not moving). For each one whose `stage`
     differs from the value in `<envelope dir>/.stage-seen`, it looks the stage up in a fixed
     table keyed on the canonical names (`docs/CONVENTIONS.md:72-86`):
     - sanity-check → `stage-1.5-sanity-check.md`
     - implement → `stage-2-gate.md` and `stage-2-implement.md`
     - converge → `stage-2c-converge.md`
     - validate → `stage-5-validate.md` and `fix-loop.md` (the fix loop runs inside validate)
     - review and review-fix → `stage-5.7-review-fix.md`, only when
       `pipeline.review_fix.enabled` is set
     - handoff → `stage-6-handoff.md` (`handoff` is not canonical, but real envelopes carry it)
   - **What it emits:** the template body as `additionalContext`, under one header line. It
     then records the stage in `.stage-seen` and stays silent for that stage from then on. It
     never reads the transcript, because compaction rewrites it and "already read" would be
     stale.
   - **After a compaction:** `reseed-context.sh` deletes the active envelope's `.stage-seen`, so
     the next stage write injects the template again.
   - **Mechanics:** the table lives in the script. A `check_contracts.py` check fails when a
     listed template is missing. Add a top-level `PostToolUse` key to `hooks/hooks.json`,
     extend its `description` string, and list no hook script in `sync-global.sh` (the
     `shell-install-parity` check).
   - **Cases in `test-hooks.sh`:** silent when the key is unset; silent for a Bash command that
     does not touch `run.json`; injects once on a stage change; silent on a rewrite with the
     same stage; silent for an unknown stage; injects again after `.stage-seen` is removed.
   - **Why the body, not a pointer:** `reseed-context.sh` injects a pointer, and pointers are
     what the transcripts show being skipped. Record that in `docs/ENFORCEMENT.md`.
   - **Trigger stays Bash only:** `run.json` was written through Bash in 667 of 667 audited
     runs. Match `.claude/pipeline/` with either slash. Run this grep on the raw stdin before
     resolving an interpreter, so the hook costs nothing on ordinary Bash calls.
   - **Size cap:** 9,000 bytes is the budget for one injection, shared by its templates (validate
     injects two). A template that fits goes in whole. One that does not goes in up to
     the last `##`/`###` heading boundary before 9,000 bytes, followed by
     `(truncated - Read <path> for the rest)`. Hook context above about 10,000 characters is
     spilled to a file, so the cap keeps the body in context. Under 400 bytes of budget left, a later template
     gets a one-line `(not inlined - Read <path>)`.
   - **Template lookup, first hit wins:** `<script dir>/../../skills/sdlc/templates/` (plugin
     root), then `$CLAUDE_PROJECT_DIR/.claude/skills/sdlc/templates/` (setup.sh install), then
     `$HOME/.claude/skills/sdlc/templates/`. No hit: silent.
   - **Parsing:** source `_pyresolve.sh` and parse with the resolved interpreter, as
     `next-action.sh` does. Never call `python3`. No interpreter: exit 0 silently. Strip `\r`
     from the stage value and `.stage-seen`. Emit `hookSpecificOutput.hookEventName:
     "PostToolUse"`. Every no-op path exits 0.
   - **Table additions:** generate-evals → `stage-3-evals.md`, only when `eval.runner` is set;
     decompose → `stage-2a-decompose.md`. `implement-<lane>` and `plan-validate` inject nothing.
     The `check_contracts.py` check also fails when a table key is not a canonical stage name
     (plus the tolerated `handoff` and `review-fix`).
   - **hooks.json entry:** `bash "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/stage-template.sh"`,
     matcher `Bash`, timeout 10.
   - **Claude only:** the skills keep their "Read ... now" pointers, which Copilot and Codex
     follow. No overlay and no shared template gains a hook note.
   - **Extra cases:** a terminal envelope is skipped; two live envelopes; a body containing
     quotes and backslashes round-trips as valid JSON; a template over the cap is cut at a
     heading.
   Files: `scripts/hooks/stage-template.sh`, `scripts/hooks/reseed-context.sh`, `hooks/hooks.json`, `scripts/ci/test-hooks.sh`, `scripts/ci/check_contracts.py`, `templates/project.json.example`, `docs/CONFIG.md`, `docs/ENFORCEMENT.md`
10. **Measure, then decide the default.** Enable it in bdt-rewrite (a one-line `project.json`
    change, made by that project's own session), run real `/sdlc` work, and re-run mine2.py.
    Record the open rate and the cost of the injected bytes in DECISIONS.md. Make it the
    default only if runs that received a template show fewer re-asks and fix-loop restarts
    than runs that did not.
    Files: `DECISIONS.md`

9b. **The flow trace checks coherence too (advisory).** The flowsim idea lives in Stage 5:
    `plan-conformance-validator` axis (b) traces the flows the plan names
    (`skills/sdlc/templates/stage-5-validate.md:78`). It checks conformance only. Add an
    advisory third section to the agent's report, "flows this diff changes that the plan does
    not mention". Examples: a branch nothing reaches, a second path that bypasses the new one,
    an ordering hazard, a double write. It never gates and never enters the fix loop. Put it in
    the agent definition, which loads on every dispatch, not only in the template. Record it
    as `data.flow_unplanned[]`.
    - **One home for the examples:** the agent file. `stage-5-validate.md` gets one line (the
      section exists, is advisory, never gates) and records the field.
    - **Schema:** `data.flow_unplanned[]` is optional, in both the standard and skill-repo `validate` shapes, so older envelopes and `--resume` still
      validate. An empty list prints nothing.
    - **Overlays:** Copilot and Codex run Stage 5 inline, so both `sdlc` overlays gain the same
      advisory section in one or two lines.
    - **Invalidated fact:** grep "two separate axes" and "two axes" in the agent, README and
      `docs/FLOW.md`, and reword by hand. Keep the agent's frontmatter description within budget.
    Files: `agents/plan-conformance-validator.md`, `skills/sdlc/templates/stage-5-validate.md`, `skills/sdlc/templates/state-schema.md`, `copilot/skills/sdlc/SKILL.md`, `codex/skills/sdlc/SKILL.md`

#### Phase 4 - `/brainstorm --grill`

11. **`templates/grill.md`.** About 30 lines covering:
    - the design tree, the frontier and rounds;
    - a question goes in a round only when everything it depends on is settled;
    - facts are found by you or a sub-agent, and only the questions downstream of a lookup wait
      for it;
    - decisions are the user's;
    - Step 5 (the chosen approach) is grilled too;
    - the session ends when no decision is open, and Step 6 writes nothing until the user
      confirms a shared understanding.

    Carry an attribution line: adapted from mattpocock/skills `grilling`, MIT.
    - **Only the delta:** Step 1 already states dependency-ordered rounds, facts vs decisions,
      sub-agent lookups and no round cap. The template points at Step 1 for those and adds only
      what `--grill` changes: the skip gate is off, Step 5 is grilled too, the end condition,
      and confirm-before-Step-6. Target under 30 lines.
    Files: `skills/brainstorm/templates/grill.md`
12. **Gate it in Step 1.** One line: "`--grill`: **read `skills/brainstorm/templates/grill.md`
    now**; it replaces the skip gate below." In every mode, a round uses
    `❓ **Qn** - **title**: body` then `➡️ recommendation`, worded so "yes" accepts it.
    Where the host has a multiple-choice picker, keep using it (recommended option first), and
    carry the same title and recommendation in its text; the ❓/➡️ lines are the plain-text
    form and the fallback. Add `[--grill]` to the canonical `argument-hint` (Claude-only key, so
    not in the overlay). Cite the template as `skills/brainstorm/templates/grill.md`, the form
    `setup.sh` rewrites. Pay
    for the bytes (about 260, against 224 of room) by cutting the repeats of the skill-repo
    path aside in Step 6 (it appears four times). Keep Step 6's detection sentence, which
    Step 8.0 points at. Mirror the flag in
    `copilot/skills/brainstorm/SKILL.md`.
    Files: `skills/brainstorm/SKILL.md`, `copilot/skills/brainstorm/SKILL.md`

#### Phase 5 - checks and version

13. **Validate and bump.**
    - Run `validate_skills.py`, `check_contracts.py` (with `--self-test`) and `test-hooks.sh`,
      the last under WSL from a WSL-made clone (a worktree made by Windows git does not open in
      WSL).
    - Run `setup-roundtrip.sh`.
    - Bump `plugin.json` and `marketplace.json` once per landed phase.
    - Reinstall on Windows and WSL and confirm the cache folder for the new version.
    Files: `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`

14. **Keep the flow map current.** `docs/toolkit-flow.html` is a self-contained interactive
    map of the toolkit's flow, shipped with the repo under `docs/` (so `setup.sh` never installs
    it). After each phase lands, flip that phase's items from `planned` to `shipped` in its data
    arrays (`PHASES`, `SKILLS`, `LOG`) and update the version line in the header. Check it
    stays one file with no external script (Google Fonts only).
    Files: `docs/toolkit-flow.html`

#### Phase 6 - memory files that load and prune themselves (hooks over prose)

Added 2026-11-28 at the operator's direction: "GOTCHA and DECISIONS.md should also be used a bit
more, or perhaps an ongoing HANDOFF markdown file - this would be bloated quickly and need
pruning automatically. Anything that can be turned into HOOKS instead of PROSE is for the best."
Today the files are only read when prose asks for them. Each step below replaces one such request
with a mechanism.

**Shared rules for every step:**
- **Claude-only hooks:** every new hook is wired in `hooks/hooks.json` and in `setup.sh` (the
  `install_pretooluse_hook_claude <script> <matcher> <label> <opt-in> <event>` and
  `install_stop_hook_claude` calls), with a wired-as assertion in `scripts/ci/setup-roundtrip.sh`.
  Extend the hooks.json `description` string. List no hook script in `sync-global.sh`; do extend
  its runtime copy if a skill cites a new script. Copilot and Codex reach the same scripts on demand
  through the skills.
- **Mechanics:** command `bash "${CLAUDE_PLUGIN_ROOT}/scripts/hooks/<x>.sh"`, short timeout. Exit
  fast in plain shell before resolving an interpreter. Parse JSON through `_pyresolve.sh`; never
  `python3`; no jq dependency. UTF-8 in and out, LF only, strip `\r` on read, cut text by
  characters. Never pass a `/`-leading value as a command argument (MSYS rewrites it); scripts read
  plan and entry text from files. Write through a temp file in the same directory, then rename.
  Every no-op and every error exits 0.
- **Config:** each new key goes in `templates/project.json.example` and `docs/CONFIG.md` (including
  its hook-to-key table).
- **Gitignore:** `.claude/HANDOFF.md`, `.claude/.handoff-sig` and `.claude/.gotcha-seen` go in this
  repo's `.gitignore` and in `setup.sh`'s `ensure_gitignored` block.

15. **`gotcha-inject.sh`: scoped gotchas when a file is touched.** A PreToolUse(Edit|Write) hook,
    inert unless `pipeline.gotchas.inject: true`.
    - **Matching, in order:** an entry's `**Paths**:` line (a new optional line, globs), then
      backticked repo paths in its body. No heading rule: here the `##` headings are topics, not
      folders. Paths are normalised (backslashes to `/`, project root stripped) before matching.
    - **What it injects:** at most three entries as `additionalContext`, each the `###` title plus
      its `**Fix**:` line (or its first 600 characters when it has none).
    - **Once per session:** `.claude/.gotcha-seen` holds the session id on its first line and the
      seen titles after it; a new session id resets it. `reseed-context.sh` clears it on
      compaction.
    - **Format:** add the optional `**Paths**:` line to `/gotcha`'s entry format. The "consult
      proactively" body paragraph shrinks to one line pointing at the hook. Leave the frontmatter
      description alone.
    - **Cases:** silent unset; silent unmatched; injects by Paths; injects by a backticked path;
      once per session; a new session re-injects; caps at three; malformed stdin fails open.
    Files: `scripts/hooks/gotcha-inject.sh`, `hooks/hooks.json`, `setup.sh`, `scripts/ci/setup-roundtrip.sh`, `scripts/ci/test-hooks.sh`, `skills/gotcha/SKILL.md`, `scripts/hooks/reseed-context.sh`, `templates/project.json.example`, `docs/CONFIG.md`, `.gitignore`
16. **Rejected alternatives reach DECISIONS.md by script.** A plan's `### Appendix: Alternatives
    Considered` is deleted with the plan, which is exactly what DECISIONS.md exists to keep.
    - **`record-decision.sh harvest --plan <file> --slug <slug>`:** a new subcommand of the existing
      writer, so title dedup stays in one place. One entry per top-level bullet in that section:
      the bold lead is the title, the rest is `why`, `rejected` is "plan alternative". It reads the
      plan itself, so titles never pass through argv.
    - **Bullet shape:** `skills/brainstorm/templates/plan.md.template` states it:
      `- **<name>.** Not chosen: <why>`.
    - **When:** `close-tasks.sh close --scope plan` gains a `plan_open_remaining` count. Stage 6
      step 3.5 runs the harvest when that count is 0, before anything deletes the plan. No plan
      file means no harvest. Under `tasks.writer: "orchestrator"` it reports instead of writing.
    - **Cases:** append, dedup, a `/`-leading title verbatim, an em dash round-trips, a plan without
      the section, CRLF plan.
    Files: `scripts/record-decision.sh`, `scripts/close-tasks.sh`, `skills/sdlc/templates/stage-6-handoff.md`, `skills/brainstorm/templates/plan.md.template`, `scripts/ci/test-hooks.sh`
17. **Prune by script.** `record-decision.sh prune` and `scripts/gotcha-prune.sh` keep each file
    under a fixed size.
    - **DECISIONS.md:** entries beyond the newest 60, or older than 180 days by their heading date,
      move to an archive.
    - **GOTCHAS.md:** entries marked `**Status**: resolved`, or whose `**Paths**:` globs all match
      nothing, move to an archive. Free-text paths are never used, because live entries cite paths
      like `C:\tmp` as examples.
    - **Archive:** beside the source, `<stem>.archive.md` (no `docs/`, which consumers lack). Its
      top holds a one-line index of every archived title in the source's heading shape, so a
      reversal search still finds it. Archive first, then rewrite the source; a re-run is
      idempotent by title. Never deletes.
    - **Trigger:** a separate Stop hook, `memory-prune.sh`, inert unless
      `pipeline.memory.prune: "archive"` (default off: in a consumer repo these files are tracked,
      and a hook that edits them unasked surprises). It does a cheap count first and runs only over
      a limit. Limits: `pipeline.memory.decisions_max` (60), `pipeline.memory.decisions_days` (180).
      It prints what moved, and which files changed, as `systemMessage`. Both scripts also run on
      demand. This repo turns the key on in its own `.claude/project.json`.
    - **Cases:** off by default; under-limit no-op; over-limit moves the oldest; a resolved gotcha
      archived; a prose-only missing path stays; index line kept; re-run idempotent.
    Files: `scripts/record-decision.sh`, `scripts/gotcha-prune.sh`, `scripts/hooks/memory-prune.sh`, `hooks/hooks.json`, `setup.sh`, `scripts/ci/setup-roundtrip.sh`, `scripts/ci/test-hooks.sh`, `templates/project.json.example`, `docs/CONFIG.md`
18. **A handoff file that is regenerated, never appended.** `scripts/handoff-state.sh` writes
    `.claude/HANDOFF.md`:
    - **Contents:** a fixed-size snapshot (at most 60 lines) built only from durable state. That
      is the branch and last 5 commits, `in_progress` envelopes with stage and quiet minutes from
      `updated_at`, open lanes, TASKS counts and the `[~]` rows, the newest 3 DECISIONS titles, the
      pending next-action, and a paste-ready prompt in the shape of
      `skills/session-handoff/references/prompt-template.md`. Any failed source degrades to `n/a`.
    - **Trigger:** a Stop hook, `handoff-refresh.sh`, default on (`pipeline.handoff.refresh: false`
      turns it off; it writes only a gitignored file). It regenerates when a signature of the
      inputs (`.claude/.handoff-sig`: the envelope `run.json` files, the lanes state, TASKS.md,
      `.claude/.next-action`) differs, or when HANDOFF.md is missing. It reads every file except
      HANDOFF.md and the signature; a vanished or half-written input skips that row.
    - **What stays out:** prose session knowledge. Decisions go to DECISIONS.md, pitfalls to
      GOTCHAS.md.
    - **Skills:** `/session-handoff` runs the script first, then adds at most 10 lines of session
      knowledge and prints the prompt. `/sdlc-status --handoff` runs the script and prints the
      file. Both call `bash scripts/handoff-state.sh` directly, which is how Copilot and Codex get
      it. `reseed-context.sh` points at `.claude/HANDOFF.md` after a compaction when it exists.
    - **Cases:** regenerated on change; unchanged when nothing moved; line cap; a git failure
      degrades; a `/`-leading DECISIONS title appears verbatim; temp file then rename.
    Files: `scripts/handoff-state.sh`, `scripts/hooks/handoff-refresh.sh`, `hooks/hooks.json`, `setup.sh`, `scripts/ci/setup-roundtrip.sh`, `skills/session-handoff/SKILL.md`, `skills/sdlc-status/SKILL.md`, `scripts/hooks/reseed-context.sh`, `scripts/ci/test-hooks.sh`, `templates/project.json.example`, `docs/CONFIG.md`, `.gitignore`

### Cross-Module Touchpoints

- bdt-rewrite: the only real consumer. Phase 3 is measured there, and its operator turns the key
  on. Its own project skills (`agy-handoff`, `apply-migration`, ...) are unaffected.
- The `test-runner` and `e2e-test-runner` agents stay in the core install: `/sdlc` Stage 5
  dispatches them even though the `/test-check` skill becomes an extra.
- The stage-template hook writes into the model's context. `docs/LOOP-HYGIENE.md` explains why
  the cost report must never do that; the new hook is the deliberate exception, and
  `docs/ENFORCEMENT.md` gets its entry under "When a rule earns a hook".
- Copilot and Codex have no PostToolUse seam, so Phase 3 is Claude-only. Their overlays keep the
  "read now" pointers.

### Open Questions

- Should `red-check` and `dependency-vetting` (new skills on `feat/extras-plugin-v2`) come along
  as extras, or be left behind? Recommendation: leave them. Nothing has used them, and the
  audit's point is fewer unused skills. After the port, delete the two old extras branches.
- Version: the old branch claimed 0.19.0 (DECISIONS.md:194-197). Phase 1 changes the install
  layout, so ship it as 0.19.0 and record that it supersedes the branch.
- The 30-minute stall threshold is a guess. The bdt complaint was at 24 hours. Revisit after
  real use, as for `lanes.sh`'s 60-minute `STALE`.
- Should the injected template replace the "**Read ... now**" lines in `sdlc/SKILL.md`? Not until
  Step 10's numbers are in.
- "Unused" is measured on this user's machines only; the repo is public. Extras keep every skill
  available, which is why nothing is deleted.

### Appendix: Alternatives Considered

- **Shrink the large `/sdlc` templates (conventional 2).** Not chosen: an unread template costs
  nothing. Revisit after Phase 3 shows which injected templates are too big to inject.
- **Delete the seven skills.** Not chosen (operator, 2026-11-27): the repo is public, and extras
  keep them one flag away. Exception: `/flowsim` is deleted (operator, 2026-11-28), because its
  idea is already Stage 5's flow trace, so nothing is lost.
- **`/flowsim` to extras, presented as the manual entry to the flow trace.** Not chosen: a second
  way into the same check costs upkeep and a resident description, and buys nothing.
- **Load-bearing audit (inversion lens).** Mostly adopted: cut descriptions, make templates
  load, turn restated rules into mechanisms. Its "post-run commit prompt" for the hand-commit
  friction is not in scope: `/sdlc`'s no-git-writes contract is a recorded decision.
- **Thin router plus hooks (first-principles lens).** Its template injection is adopted. Not
  adopted: grill on by default with `--quick` (operator chose a flag), and moving `repo-health`
  and `repo-onboarding` to extras (both were used: 3 sessions each).
- **Quick-reference handbook (cross-domain lens).** Run card / triggered manual / archive, with
  a per-release read audit. Partly adopted: the mining scripts are kept so the audit can be
  re-run. A full three-layer restructure is not.
- **Two poles, one spine (constraint-removal lens).** Its "judgement stays prose, the
  deterministic part becomes a hook or script" rule is the test used for Phases 2 and 3; a
  per-rule audit of every skill is not in scope.
- **An appended HANDOFF.md log.** Not chosen: it grows without bound and needs pruning by
  judgement. A regenerated snapshot (step 18) is the same size every time.
- **Grill on by default.** Not chosen (operator): it undoes Step 1's skip gate, and the
  transcripts show the user dislikes questions the data can answer.
