## Brainstorm Result: Parallel-agent setup in onboarding (`lanes.sh doctor`)

### Direction
A new deterministic `lanes.sh doctor` proves a repo is ready for parallel lanes before the
first real one. It creates a throwaway trial lane and runs `lane_setup` with retries. It times
the lane test command, checks the runner allowlist, and lists commit hooks without running
them. It suggests lease names for ports and databases, removes the lane, and prints one line
per check. `/repo-onboarding` gains an opt-in step: one Step 3 question (default *not now*),
plus a `--parallel` mode for already-onboarded repos. That step asks the decisions, writes the
`pipeline.parallel.*` keys and `.worktreeinclude`, runs `doctor`, and runs a bounded
config-fix loop on its output. `/orchestrate-parallel-agents` warns once before a project's
first lane when setup never ran.

Chosen after a `--grill` session and a comparison with nine other worktree-agent tools. They
all copy gitignored files and run a setup command. None of them runs a trial worktree, splits
tests into fast and gate tiers, fills in an allowlist for headless agents, or looks for commit
hooks. Review page: https://claude.ai/artifact/Geq1bBmMnokdKPR1FzjwyX. The repeatable checks
are a script, not prose, under AGENTS.md "When a rule earns a hook". Every bdt-rewrite
failure (broken venv, gitignored test inputs, suite past the 10-minute Bash limit, dead allow
patterns, full-suite commit hook) maps to one doctor check.

### Conventions & reuse
- Follow: `lanes.sh` subcommand dispatch and the usage header the `usage()` sed reads — `scripts/lanes.sh:48-120`, `scripts/lanes.sh:123`, dispatch at `scripts/lanes.sh:461-670`
- Reuse: `run_setup` (honours `lane_setup_retries`) and `check_setup` — `scripts/lanes.sh:296`, `scripts/lanes.sh:321`
- Reuse: `lanes.sh create --no-task-row` / `remove --force` for the trial lane — `scripts/lanes.sh:50-63`, `scripts/lanes.sh:637`
- Reuse: `check_allowlist` + `resolve_allowlist`, exposed as `runner.sh check-allowlist` so the rule has one expression — `scripts/runner.sh:315`, `scripts/runner.sh:335`
- Reuse: `scripts/ci/test-parallel.sh` throwaway-repo cases and `ok()` — `scripts/ci/test-parallel.sh:31`, lane-row cases at `:1647`
- Reuse: the Step 3 one-batch question table — `skills/repo-onboarding/references/step-3-choices.md`
- Reuse: the `setup_cmd`/`setup_retries` config-reader pattern for `fast_test_command`, `test.unit` and `gate_command`, not a new parser — `scripts/lanes.sh:245-290`
- Reuse: the `scripts/py.sh --print` interpreter probe that `emit_event` uses, for timing with a timeout (stock macOS has no `timeout`; never a bare `python3`) — `scripts/lanes.sh:181-185`, `subprocess.run(timeout=...)` as in `scripts/close-tasks.sh:1220`
- Follow: gate in `SKILL.md`, body in `references/` — AGENTS.md "docs/ vs references/"
- New (justified): `skills/repo-onboarding/references/parallel-setup.md`, because the step is opt-in, and a declined onboarding should never load it

### Premises
- `/repo-onboarding` has no Copilot or Codex overlay; one canonical file serves `claude copilot codex` — `skills/repo-onboarding/SKILL.md:12`
- `setup.sh` copies `scripts/` into consumers by default, so `lanes.sh` resolves on every runtime — `setup.sh:20`
- `runner.sh` checks the allowlist only at `start`/`resume` — `scripts/runner.sh:358`
- `lanes.sh remove` deletes the worktree and the `lane/<name>` branch — `scripts/lanes.sh:660-662`
- Orch §14 forbids wiring into `setup.sh` or hooks and editing project hooks — `skills/orchestrate-parallel-agents/SKILL.md:302`
- A Claude Code `WorktreeCreate` hook replaces default worktree logic, and `.worktreeinclude` is then not processed — https://code.claude.com/docs/en/worktrees.md
- `repo-onboarding` is ~4.9k tokens, close to the 5k post-compaction re-attach cap — TASKS.md row "Keep every SKILL.md under ~4,500 tokens"

### Baseline & exit measurement
- `bash scripts/ci/test-parallel.sh` → today all `ok`; exit: all `ok`, plus the new doctor and check-allowlist cases
- `python scripts/ci/check_contracts.py` and `python scripts/validate_skills.py` → pass before and after
- `wc -l skills/repo-onboarding/SKILL.md` → 279 today; exit ≤ 290 (the gate only)

### Pins and forward behaviour
- Pin: a declined or headless onboarding writes no `pipeline.parallel.*` key and never opens `parallel-setup.md`.
- Pin: `doctor` never edits, runs or bypasses a project hook, and never leaves a lane, branch or TASKS.md row behind (unless `--keep`).
- Pin: `runner.sh start` keeps refusing the same allowlists it refuses today — guarded by the existing dead-pattern cases in `test-parallel.sh`.
- Forward: `.claude/parallel/` becomes an always-written onboarding `.gitignore` line — `skills/repo-onboarding/SKILL.md` Step 5.

### Implementation Steps

#### Phase 1 — The deterministic core
1. **`runner.sh check-allowlist [LIST]`.** A new subcommand. With no argument it reads the
   configured `pipeline.parallel.runner.allowed_tools` through `cfg_get` only (no runner NAME or
   `status.json` exists for this call, so not `resolve_allowlist`'s `get` path; test under `set -u`);
   a positional LIST must survive the flag parser; it runs `check_allowlist` and exits 0 when the
   list is clean, 2 when a pattern can never match (same message as today). No claude call and
   no state written. Add it to the usage header. It takes no runner NAME, so dispatch it before the `$NAME`
   validation (where `status`, `tick` and `report` exit early), with `$PY` and `$PROJ` set for `cfg_get`.
   Files: `scripts/runner.sh`, `scripts/ci/test-parallel.sh`
2. **`lanes.sh doctor [--keep] [--threshold-min N]`.** It creates `onboard-trial`
   with `--no-setup --no-task-row` (create would otherwise run `lane_setup` itself, so setup
   would run twice and the retry count would be wrong), removing a leftover one first only when it has no unlanded commits,
   then runs `run_setup` + `check_setup`. It times `fast_test_command`, else `test.unit`,
   through the `py.sh` interpreter's `subprocess.run(timeout=600)`, measured with `date +%s`; the threshold defaults to 5 minutes. It calls
   `runner.sh check-allowlist`, then reads hooks without running them: `.claude/settings.json`
   PreToolUse entries mentioning `git commit`, `.git/hooks/pre-commit` (non-sample), `.husky/`,
   `.pre-commit-config.yaml`, and a `WorktreeCreate` hook (warns that it disables
   `.worktreeinclude`). It suggests leases from compose `ports:` and a `DATABASE_URL`-shaped
   key in `.env.example`. This is best-effort line matching with no YAML parser: `skip` when unsure,
   and the likeliest place for the effort to run over. Create and remove run with
   `LANES_NO_EVENTS=1` (new; `emit_event` returns early), so a doctor run writes no lane.opened or
   lane.closed events. Document `LANES_NO_EVENTS` in the lanes.sh header comment. The timed test command runs
   from Python with an absolute-path bash (bare `bash` resolves to WSL bash on Windows) and
   `encoding="utf-8", errors="replace"`. Then it removes the lane. Output is one line per check,
   `doctor: <check> ok|warn|fail|skip <detail>`, ending in
   `doctor-complete: fail=<n> warn=<n>`. Exit 0 with no `fail`, 1 with any. A repo with no
   commits gives `skip` with a reason. Add it to the usage header (the `usage()` sed reads
   lines 48-120; extend that range if the header grows).
   Files: `scripts/lanes.sh`
3. **Doctor test cases** in throwaway repos with a fake test command: setup ok / setup fails
   after retries; tests under and over the threshold (use `--threshold-min` with a sleeping
   fake); a dead allowlist pattern; each hook kind detected and not executed (the hook writes
   a marker file, and the test asserts the marker is absent); a WorktreeCreate warn; compose
   port and DB lease suggestions (fixtures, including a compose file it must `skip`); no events
   written; scratch files live under a `mktemp` dir passed to Python in `cygpath -w` form where both
   sides touch it (Git Bash `/tmp` is not Windows Python's `/tmp`); a leftover trial lane; no lane, branch or TASKS row left
   afterwards; a no-commit repo skip.
   Files: `scripts/ci/test-parallel.sh`

#### Phase 2 — The prose callers
4. **`references/parallel-setup.md`** (the onboarding step body). In order:
   - detect and propose `migrations_dir` and `max_writers: 2`, and `.worktreeinclude`
     candidates (small gitignored files the tests read, never large or private data,
     multi-select);
   - ask about `review_required_paths`, suggesting protected paths named in CLAUDE.md/AGENTS.md;
   - build `runner.allowed_tools`: read tools, one exact `Bash(...)` per lane command,
     git status/diff/log/add/commit, never push;
   - ask before creating the trial lane, then run `lanes.sh doctor`;
   - on `fail`/`warn`, fix only toolkit config (`lane_setup` flags such as `--link-mode=copy`,
     includes, the test subset), asking before each change, at most 2 doctor re-runs. A test
     needing a missing gitignored input is a project fix, reported and added to GOTCHAS.md;
   - set the test tiers: under the threshold, `test.unit` becomes `fast_test_command`;
     over it, `test.unit` becomes `gate_command` and the owner names a subset that doctor
     re-times;
   - write hooks and their per-lane-commit cost, plus lease suggestions, to the report
     and GOTCHAS.md;
   - on a re-run, change only `pipeline.parallel.*`, `.worktreeinclude` and `.gitignore`,
     shown next to the existing values first.
   - bucket every `pipeline.parallel.*` key from `templates/project.json.example` as detected,
     not applicable or unknown, the same registry rule as onboarding Step 1.7;
   - an explicit `--parallel` with nobody to answer takes the defaults, writes the keys,
     `.worktreeinclude` and `.gitignore` (no trial lane, since that needs a yes), and names each
     assumption in the report. Only overwriting an existing key needs confirmation;
   - shipped prose names the commands as `bash scripts/lanes.sh doctor` and
     `bash scripts/runner.sh check-allowlist`, never a bare `.sh` path or `python3`.
   Files: `skills/repo-onboarding/references/parallel-setup.md`
5. **Onboarding gate.** Add one row to the Step 3 question table ("Will you run parallel
   agents or runners here?", default *not now*; headless = not now). Add a ≤6-line Step 5.6
   gate in `SKILL.md`: when yes or `--parallel`, and `scripts/lanes.sh` resolves, **read
   `references/parallel-setup.md` now**. Add `.claude/parallel/` to the Step 5 always-written
   lines. Add one Step 6 report line naming `--parallel` when it was declined or skipped as
   headless. The rest of onboarding still writes its files, so a skipped step never reads as a stall.
   Files: `skills/repo-onboarding/SKILL.md`, `skills/repo-onboarding/references/step-3-choices.md`
6. **Orch first-lane warning.** In §5, before a project's first lane: when no
   `pipeline.parallel.*` key is set and no doctor run is on record, print one line
   (`parallel setup never ran: run bash scripts/lanes.sh doctor, or /repo-onboarding --parallel`) and
   continue. Mention `doctor` in `references/lanes-and-hooks.md`.
   Files: `skills/orchestrate-parallel-agents/SKILL.md`, `skills/orchestrate-parallel-agents/references/lanes-and-hooks.md`

#### Phase 3 — Docs, version, dogfood
7. **Docs and version.** Add `lanes.sh doctor` to the README "Supporting scripts" section and
   rewrite the existing step 5 of the README quick setup guide (do not add a new step).
   Edit names by hand, never with a global substitution, then run the same-command-twice grep
   from `docs/CONVENTIONS.md`. Add a `docs/CONFIG.md` note on
   how onboarding fills `pipeline.parallel.*`. Bump `plugin.json`, the extras `plugin.json`
   and `marketplace.json`. Check `sync-global.sh` parity (no new repo-root dir expected).
   Files: `README.md`, `docs/CONFIG.md`, `.claude-plugin/plugin.json`, `extras/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`
8. **Dogfood (manual).** First a scratch Python repo (uv + pytest, a test reading a gitignored
   CSV, a pre-commit hook that writes a marker, compose with a published port): run
   `/repo-onboarding --parallel`. Then on bdt-rewrite, message orch-agent first, run
   `lanes.sh doctor` and `/repo-onboarding --parallel` without writing, and compare against
   bdt's hand-set keys. Include a `/mnt/<drive>` worktree path (WSL/NTFS), where the venv trap
   was measured. Record the gaps as TASKS rows.
   Files: none (manual)

### Cross-Module Touchpoints
- `/repo-onboarding` → `lanes.sh doctor` → `runner.sh check-allowlist`: one rule expression, two callers.
- `/orchestrate-parallel-agents` §5 → doctor (warning only).
- GOTCHAS.md capture: hooks, missing gitignored inputs and lease suggestions land there for `gotcha-inject` to surface later.
- `/sdlc-status` and the lane TASKS rows: untouched; the trial lane uses `--no-task-row`.

### Open Questions
- **Runtimes (decided):** the onboarding step runs on all three, gated on `scripts/lanes.sh` resolving. No overlay is needed.
- **Threshold (decided):** 5 minutes, half the 10-minute runner Bash limit; tunable per run with `--threshold-min`, with no config key until someone needs one.
- **No doctor record (decided):** the orch warning keys off "no `pipeline.parallel.*` key set". A doctor run writes no state; adding a `.claude/parallel/doctor.json` record can wait.
- **Doc drift, noted and left alone:** AGENTS.md says `merge-queue.sh` is the only script that writes git refs, but `lanes.sh create`/`remove` already make and delete `lane/*` branches. Doctor adds no new kind of write.
- **Lane-setup trust:** `lane_setup` runs a `project.json` command with no trust check, unlike `stop-gate` (`BRAINSTORM_TRUST_STOP_GATE`). Filed as its own TASKS row, out of this plan's scope.

### Appendix: Alternatives Considered

- **All-prose onboarding step.** Not chosen: the trial lane, timing and allowlist check give the same answer every time, and prose gets skipped (the audited run read zero of nine "Read now" templates); a script is testable.
- **Setup mode inside /orchestrate-parallel-agents.** Not chosen: keeps it Claude-only and finds it only on first use; onboarding is where per-repo config is already decided.
- **Both entry points sharing one reference.** Not chosen: superseded by `lanes.sh doctor`, which gives both callers one shared expression without a shared prose file.
- **Doctor only, no onboarding step.** Not chosen: cheapest, but leaves the decisions (includes, review paths, test subset) to whoever starts the first lane, which is how bdt-rewrite ended up hand-tuned.
- **Always run parallel setup in every onboarding.** Not chosen: adds questions and a trial lane to repos that will never run lanes.
- **Config only, no trial lane.** Not chosen: the venv and gitignored-input traps only show in a fresh worktree.
- **Refuse lanes until setup ran.** Not chosen: blocks small repos that need no `lane_setup`.
- **Time a trial commit to measure hook cost.** Not chosen: could run a 10-minute suite during onboarding; detection plus a reported cost is enough.
- **Containers instead of worktrees (Sculptor, container-use, Codex cloud).** Not chosen: a different architecture, out of scope for a setup step.
