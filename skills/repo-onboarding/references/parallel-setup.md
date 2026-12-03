# Step 5.6 — parallel-agent setup (body)

Loaded by `skills/repo-onboarding/SKILL.md` Step 5.6, only when the owner said yes to the
parallel question or passed `--parallel`, and `scripts/lanes.sh` resolves. A declined or
headless onboarding never opens this file and writes no `pipeline.parallel` key.

The deterministic checks live in `bash scripts/lanes.sh doctor`; this file is the decisions
around it. Never edit, run or bypass a project git hook, and never leave a trial lane behind.

## 1. Decide

Show each proposal next to any existing value before writing. Ask in one batch (the Step 3
question UI), recommended default first.

1. **Keys.** Detect and propose `pipeline.parallel.migrations_dir` (the folder of numbered
   revision files) and `max_writers: 2`. Propose `lane_setup` from the stack, building
   dependency folders there rather than copying them.
2. **`.worktreeinclude`.** Multi-select over small gitignored files the tests read (`.env`,
   local config, small fixtures). Never offer large or private data (captures, production
   exports): every lane gets a copy. A test input nobody lists is found by `doctor`, not here.
3. **`review_required_paths`.** Ask, suggesting the protected paths `CLAUDE.md` / `AGENTS.md`
   name. Default empty = off.
4. **`runner.allowed_tools`.** Build it: read tools (`Read,Edit,Write,Glob,Grep`), one exact
   `Bash(<prefix>:*)` per command a lane runs (the test command, the setup tool), and
   `git status`, `git diff`, `git log`, `git add`, `git commit`. Never `git push`. A
   `Bash(<prefix>/:*)` entry can never match; `doctor` flags it.
5. **Registry.** Put every `pipeline.parallel` key from `.claude/project.json.example` in a
   bucket: detected, not applicable or unknown, as in Step 1.7. Report the unknown ones.

Add `.claude/parallel/` to `.gitignore` if Step 5 did not (it should have).

## 2. Run doctor

Ask before creating the trial lane: it makes a worktree and a `lane/onboard-trial` branch and
removes both afterwards. On no, write the config and report that `doctor` never ran.

```bash
bash scripts/lanes.sh doctor
```

It prints one `doctor: <check> ok|warn|fail|skip <detail>` line per check and ends with
`doctor-complete: fail=<n> warn=<n>` (exit 0 with no `fail`, 1 with any). The checks: `setup`,
`tests` (timed against `--threshold-min`, default 5), `allowlist`
(`bash scripts/runner.sh check-allowlist`, exit 2 on a pattern that never matches), `hooks`
(read, never run), `worktree-create` and `leases`. `--keep` leaves the trial lane for you to
inspect; remove it with `bash scripts/lanes.sh remove onboard-trial --force` afterwards.

## 3. Fix loop

Read every `warn` and `fail`. Fix only toolkit config, asking before each change, and re-run
`doctor` at most twice:

- `setup` fails: adjust `lane_setup` (`--link-mode=copy`, `--reinstall` on a `/mnt` drive under
  WSL), `lane_setup_retries`, or the includes.
- `allowlist` fails: correct the pattern.
- `tests` over the threshold: see section 4.
- A test that needs a gitignored input missing from the lane is a project fix, not config.
  Report it and add it to `GOTCHAS.md`; do not widen `.worktreeinclude` to large files to hide it.

After the second re-run, stop and report what is still red. A third attempt guesses.

## 4. Test tiers

- Under the threshold: the `test.unit` command becomes `pipeline.parallel.fast_test_command`.
- Over it: `test.unit` becomes `pipeline.parallel.gate_command` (the queue's full suite may be
  slow), and the owner names a fast subset as `fast_test_command`; re-run `doctor` to time it.

`fast_test_command` is one command, no `cd`, `&&`, `;` or pipes, so a runner's `Bash(<prefix>:*)`
entry can match it and finish under the runner's 10-minute Bash limit.

## 5. Record what doctor only reports

Write to the Step 6 report and `GOTCHAS.md`: each commit hook found and its per-lane-commit
cost (a full-suite hook runs on every lane commit), a `WorktreeCreate` hook (it replaces the
worktree logic, so `.worktreeinclude` is not processed), and the lease names doctor suggests
for ports and databases (`bash scripts/lease.sh acquire`). These are suggestions: write none
into the project's hooks.

## 6. Re-run and headless

- **Re-run** (`--parallel` on an onboarded repo): change only `pipeline.parallel`,
  `.worktreeinclude` and `.gitignore`, each shown next to its existing value first.
- **`--parallel` with nobody to answer:** take the defaults, write the keys, `.worktreeinclude`
  and `.gitignore`, skip the trial lane (it needs a yes) and name each assumption in the report.
  Only overwriting an existing key needs confirmation.
