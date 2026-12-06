# Stage 6 — Hand off (shared)

Canonical for `/sdlc`. No branch, no push, no PR; no commit either unless step 5 runs — `/sdlc`
stops at the edge of git and hands you a validated working tree; the DO-NOT list of git commands
this stage never runs lives in `skills/sdlc/SKILL.md` Stage 6 itself, not here.

**Ordering is load-bearing.** Close-out (step 3) and the terminal `run.json` write happen
**before** gotcha capture (step 4), which ends in a confirm prompt. A run that dies at that
prompt used to complete the secret scan, print the diff, and never touch `TASKS.md` — this
order is the difference between "usually closes" and "closes."

1. **Secret scan** the changed files — **read `skills/sdlc/templates/secret-scan.md` now**
   and run it. **Warn-only**: surface findings (file:line) but never block. HIGH findings
   get a `⚠ HIGH:` prefix and a note that GitHub Push Protection on public
   remotes may reject a later push — worth scrubbing before you commit.

2. **Report the diff; step 5 is the only commit.** Build the file list and the suggested `git add` from the
   sidecar's filtered `files_changed` (`implement.json`, or `converge.json` when decomposed), never from
   `git diff --stat` — the stat also counts another session's uncommitted files. Show per-file
   `git diff --stat -- <those paths>`, the list, and a **suggested** commit message: ONE subject
   line, at most 72 characters, `<type>: <summary>` (`feat`, `fix`, `docs`, `refactor`, `test` or
   `chore`) — no body and no list of changed files (the diff shows them). Print each
   `shared: true` path apart as `shared (stage by hunk): <path>` and leave it out of the `git add` line;
   record them in `handoff.json` `data.shared`. Print each `unreported: true` path as
   `⚠ unreported change: <path> — an agent edit it did not list, or another session's; check before staging`,
   leave it out of the `git add` line (staging another session's file is the failure this list
   exists to prevent), and record them in `data.unreported`. Leave the working tree exactly
   as the pipeline produced it.
   ```
   Suggested commit (run yourself when ready):
     git add <files>
     git commit -m "feat: <summary>"
   ```
   **Co-author trailer — read `coauthor_trailer` from `.claude/project.json` first.** Only when
   it is literally `true`, end the suggested message with a blank line and
   `Co-Authored-By: Claude <noreply@anthropic.com>` (the one allowed addition to the single line).
   Absent, `false` or anything else: the message
   and `handoff.json` `suggested_commit_msg` contain **no** `Co-Authored-By` (or any other
   attribution) line — if you drafted one by habit, strip it before reporting or writing the sidecar.
   **Range semantics**: process tasks in order; the changes from all tasks
   accumulate in the working tree. You decide how to slice commits (per task,
   or one bundle). Sanity-check (1.5) ran once up front; Stage 5's plan check and
   flow trace ran once at the end over the shared parent plan.

3. **Close out — via the script, not by hand.** Under `run.json.data.tasks.writer: "orchestrator"` this
   step only **reports**: skip every `TASKS.md` write below and go to **Report-rows mode** at the end of
   this step.
 A procedural script does the flip so the
   close-out can't be forgotten or drift between runtimes: run
   `bash scripts/close-tasks.sh close --file TASKS.md --scope <plan|resolved> ...` and read
   its JSON result back — never edit `TASKS.md` checkbox state directly here. (`setup.sh`
   ships this script under the repo-local `scripts/` tree unless the consumer chose
   `--no-copy-scripts` **or never ran `setup.sh` at all — a Claude-plugin-only install
   (README Option A) never receives `scripts/`, the same missing-path shape**; if the path is
   missing, fall back to the plugin root's `scripts/close-tasks.sh` (the skill's base directory
   two levels up, `<base>/../..`), then `~/.claude/brainstorm-toolkit/scripts/close-tasks.sh`
   (the global shell install); only when none exists, report a **known install gap**, not
   politely, and skip close-out rather than failing the whole hand-off — the pipeline still
   delivers a validated tree.) **Close in place:** when `pipeline.tasks.close_in_place` is `true`
   (read with graceful skip; default false), add `--in-place` to every `close` call below — the
   rows flip to `[x]` where they stand and `moved[]` is empty, so `TASKS.md:N` line citations hold.

   - **Plan-file run** (Stage 0 resolved a `.md` plan path):
     `bash scripts/close-tasks.sh close --file TASKS.md --scope plan --key <feature_slug> --plan-file <plan_file>`.
     This closes only the `[~]` rows Stage 0 marked for **this** plan (matched by the
     `_plan:` tag, with a legacy path-substring fallback for untagged rows) — never "any row
     referencing this plan." A row tagged for a *different* plan is left alone; a row whose
     `_plan:` tag looks like a writer/reader mismatch (right path, wrong key) lands in
     `unmatched` instead of being guessed-closed. On `--resume` (which skipped Stage 0) this
     re-derives matched rows straight from `TASKS.md` on disk via the `_plan:` key — never
     from session memory, because there is no session memory to read.
   - **Task id / range / ad-hoc-description / queue item** (no `_plan:` key applies, or —
     for a queue item — applying the plan key would sweep in its siblings):
     write the resolved row id(s) from `run.json.data.tasks.resolved[]` — written at Stage 0
     for a task-id/range/ad-hoc run, or at envelope creation for a queue item
     (`skills/sdlc/templates/queue-mode.md`) — one per line to a temp file and run
     `bash scripts/close-tasks.sh close --file TASKS.md --scope resolved --ids-file <file>`.
     This closes **exactly** those rows — a queued item's siblings sharing its `_plan:` key
     are never touched, because this scope never looks at the `_plan:` tag at all.
   - **Re-entry rows this same Stage 6 is about to append (below) are never in scope** —
     they don't exist yet when the script runs, so a later `--resume` that reaches Stage 6
     again can't close its own re-entry rows by construction (they land `[ ]`, and neither
     scope above ever touches a `[ ]` row it didn't explicitly ask for).

   **Auditability — write the script's result into `handoff.json`, don't discard it.**
   The script's JSON output (`{match_key, matched[], closed[], moved[], unmatched[]}`) becomes
   `stage-outputs/handoff.json`'s `data.tasks` verbatim. `moved[]` is kept separate from
   `closed[]` even though today they're always identical (the flip and the section move are
   two edits; a future partial-failure run can do one without the other). If a plan-file run
   genuinely matched zero rows, that's an empty `matched`/`closed`/`unmatched` — expected, not
   a miss; say so in the report rather than treating it as an error.

   **Regenerate the action items — right after close-out, before step 4** (skipped under `writer:
   "orchestrator"`: `waves --write` and the reassess tags write `TASKS.md`-derived files and rows). Run
   `bash scripts/close-tasks.sh waves --file TASKS.md --gate` and read its `{enabled, file, reason}`:
   the rule is off if `pipeline.action_items.enabled` is `false` (a veto, whatever files exist), on
   if `true`, and when absent on only if the file named by `pipeline.action_items.file` (default
   `ACTION_ITEMS.md`) exists and its first line is the generated banner (`<!-- generated — edit TASKS.md`).
   Read both keys first; never test the default name when `file` is set — do not `ls ACTION_ITEMS.md`.
   A hand-written file is never overwritten (the script reports `write_skipped`). Not enabled, or
   `scripts/close-tasks.sh` unresolvable (the install gap above): skip silently and leave
   `data.waves` absent. Otherwise run
   `bash scripts/close-tasks.sh waves --file TASKS.md --write <file from --gate>` and read the JSON from the
   pipe or a repo-relative path — never Git Bash `/tmp`, which the Python body cannot see on
   Windows. Keep only its `summary` object and `overlaps[]` for `handoff.json` `data.waves` (plus
   `rejected[]` below) — never the full JSON. A non-zero exit skips the step; it never fails
   Stage 6.

   **Reassess gate.** When `pipeline.action_items.reassess` is `true` **and** the JSON's
   `open_hash` differs from the contents of the bare file `.claude/pipeline/.action-items-hash`
   (absent counts as differs): **read `skills/sdlc/templates/action-items-reassess.md` now** and
   run it. Otherwise do not open it.

   **Seam on unmatched.** A non-empty `unmatched[]` means at least one row looked like it
   belonged to this run but didn't get closed (a key mismatch, an ambiguous match, or a
   resolved id that no longer exists on disk) — drop the reconciliation seam so it doesn't
   silently rot:
   `line='{"cmd":"/sdlc-status --reconcile","source":"sdlc","confirm":true}'; grep -qF "$line" .claude/.next-action 2>/dev/null || echo "$line" >> .claude/.next-action`
   and print `Next: /sdlc-status --reconcile` inline as the same graceful-degrade fallback
   every other seam write uses.

   **Also leave re-entry rows** (under `writer: "orchestrator"` they go to `tasks_report.add` instead) so the queue keeps the follow-up (`/sdlc`
   opens no PR, so these are conditioned on delivery, not a PR number): when the
   changed-files gate flagged the **deploy-delta** surface, append
   `- [ ] (P1) rebuild <env> for <slug> (dependency change — rebuild, not restart) — plans/<slug>.md`;
   and a `- [ ] (P2) verify <slug> deployed — /repo-health`
   row closes the loop. These are appended `[ ]` (pending), never `[~]` — see the exclusion
   note above.

   **Then print the manual-verification line** from `.claude/project.json` `stack.*`
   (all keys optional): the deploy-delta case prints `stack.rebuild` (a dependency
   changed, so a plain restart would run stale code), otherwise `stack.up`; append
   `stack.url` when set. This is a **printed suggestion, never auto-run** — the user
   asked for a validated tree, not a running one. When a needed key is absent, say
   which key would supply it rather than guessing a command:

   ```
   Verify: docker compose up -d --build --force-recreate   # stack.rebuild (dependency change)
   Open:   http://localhost:3000                            # stack.url
   ```

   **Report-rows mode (`writer: "orchestrator"` only).** Write the resolved needles from
   `run.json.data.tasks.resolved[]` (the scope gate wrote them for a plan-file run) one per line to a temp
   file and run `bash scripts/close-tasks.sh close --file TASKS.md --scope resolved --ids-file <file> --dry-run`
   (works for every input shape; read-only, `[ ]` and `[~]` rows both match). Build
   `tasks_report = {close: <its closed[]>, add: [...]}` where `add` holds the full text of every row the run
   would have appended — the re-entry rows above, the unattached `_manual_` row (`bug-triage.md`), the
   soft-stop debt row (`changed-files-gate.md`), the doc-drift row (`convention-grounding.md`) and an
   ad-hoc description's own row. Print both lists. Write `tasks_report` **before** `handoff.json`, as its
   `data.tasks_report` (omit `data.tasks`). Say in the hand-off line that `/sdlc-status --reconcile` reports
   these rows open until the orchestrator applies the report.

   **State write — right here, before step 4.** `stage-outputs/handoff.json` =
   `{branch, files_changed[], committed: false, suggested_commit_msg, data: {commit: {requested, reason}, tasks: {match_key,
   matched[], closed[], moved[], unmatched[]}, waves: {summary, overlaps[], rejected[]}}}`
   (`waves` omitted when the regenerate step skipped). **Always set `run.json.status` to a settled
   value** (`complete` when finished, or `paused` — a resumable state that `--resume` picks
   up, not a terminal one; see `skills/sdlc/templates/state-schema.md` — if you stopped
   mid-pipeline) **now** — never leave it
   `in_progress`, and never defer this past step 4's confirm prompt, or `/repo-health` and
   `/sdlc-status` will (correctly) flag it as a stale run and `TASKS.md` will show rows still
   open on a run that actually finished. **Also set `run.json.next_action = {cmd, confirm}`**
   when the run proposes a follow-up — on pause the `/sdlc-status` / `--resume` command, on
   complete the primary re-entry (e.g. `/repo-health`, or `/sdlc-status --reconcile` when
   `unmatched` was non-empty) — so `/sdlc-status` recovers the handoff after the fire-once
   sentinel; omit when there's none. This holds for **retro / validation-only runs** too
   (Stage 2 skipped because the code already landed): advance `run.json.stage`/`stages_completed`
   as each validation sidecar is written, add `implement` to `stages_skipped` (`data.skip_reasons.implement`: why), and close on a
   terminal `status` — never leave a `parse`-stage envelope `in_progress` with sidecars already
   on disk.

3.5. **Record decisions — via the script, not by hand.** For each call this run
   made that a future session could reasonably reverse, append one line:
   `bash scripts/record-decision.sh add --slug <feature_slug> --title "<what was chosen>" --rejected "<the alternative>" --why "<the reason>" --evidence "<command + result, or file:line>"`
   Idempotent on `--title`, so a resumed run cannot double-write.

   **Record only what a re-reading of the diff would NOT reveal.** A decision
   earns a line when the alternative was plausible and the reason is not visible
   in the code: a path chosen because of a `git check-ignore` result, an ordering
   chosen to make a status code reachable, a library not used. Skip anything
   obvious from the diff — this file is small and stays useful only if it is.

   **`--evidence` takes provenance, never a claim.** A command and its exit code,
   a `file:line`, a measured number. Not "this works". A self-report written here
   is read by the next session with more authority than it earned, and this
   pipeline has produced confidently wrong self-reports before (a suite reported
   green that was green on one OS only; a `chmod` reported applied that is a
   no-op on Windows). Anything you did not verify by running it does not go in.

   **Plan alternatives:** when the `close --scope plan` output reports
   `plan_open_remaining` 0 and a plan file exists, also run
   `bash scripts/record-decision.sh harvest --plan <plan file> --slug <feature_slug>` before
   anything deletes the plan. It records the plan's `Alternatives Considered` bullets, deduped by
   title. Under `tasks.writer: "orchestrator"` add `--dry-run` and report the entries instead.

   Zero decisions worth recording is a normal outcome — write nothing rather than
   padding. The reseed hook points a post-compaction session at this file, so a
   line that merely restates the diff costs tokens on every future reset.

4. **Capture at loop-exit + seam** — run the shared protocol in
   `skills/gotcha/SKILL.md`. Auto-draft a gotcha **only** on an objective
   trigger — a test/eval/flow-trace fix-loop that **failed-then-recovered**, or the
   user voicing surprise — route it through gotcha's dedup, and one-tap confirm.
   **Second trigger — a recurring review catch.** Read this run's
   `run.json.data.review_findings[]` (absent ⇒ skip). For a `fixed` entry whose `category`
   (never `uncategorized`) is also `fixed` in **≥ 2 other envelopes**, draft one gotcha — or a
   proposed `pipeline.implement.must_follow` line when the trap is a rule to follow rather than a
   pitfall — and send it through the same dedup-and-confirm; never write `GOTCHAS.md` or
   `project.json` silently. How to count:
   - **Slug match:** compare categories lowercased, with `_` and spaces mapped to `-`, trimmed.
   - **Find the others:** glob `.claude/pipeline/*/run.json`, skip this run's own directory (its
     `feature_slug`), read only `data.review_findings`.
   - **Count envelopes, not entries:** an envelope counts once if it has ≥ 1 `fixed` entry in the
     category. Any `status` counts except `abandoned`.
   - **The drafted line** names the category slug, the number of earlier runs, and one example
     file + summary from them. A `must_follow` line is a proposal shown to the user, never written
     to `project.json`.

   Noise budget: **at most one drafted line per run** (pick the category with the most earlier
   matches), and none when only one earlier envelope matches. The cap covers both triggers: if the
   fix-loop trigger or a user surprise already drafted a gotcha this run, skip the recurrence
   draft (or fold it into that one). Cost is a glob and a read of small JSON files; do it only
   when this run's own `review_findings` has a `fixed` entry.
   A clean run stays silent (no vibe-gating). If capture is **declined/deferred**,
   drop the seam sentinel instead — append ONE structured line, deduped by `cmd`
   (multi-slot: it now coexists with the pipeline handoff instead of racing it;
   see `docs/SEAM.md`):
   `line='{"cmd":"/gotcha <drafted text>","source":"sdlc","confirm":false}'; grep -qF "$line" .claude/.next-action 2>/dev/null || echo "$line" >> .claude/.next-action`
   (never a bare `/gotcha`). On Codex (as a fallback until its `.codex/hooks.json` Stop hook is wired+trusted) also print `Next: /gotcha …`
   inline so the seam degrades gracefully. **By this point `TASKS.md` is already closed and
   `run.json` is already terminal** — a run that dies at this step's confirm prompt still
   hands back a correctly closed backlog.

5. **Commit — opt-in, last.** Runs after steps 3 and 4, so the commit holds nothing the run did not
   produce. Resolve `requested`: `--no-commit` is off; else `--commit` is on; else
   `pipeline.handoff.commit` (default `false`). Write `data.commit = {requested, reason}` and, when
   not committing, one `commit: skipped (<reason>)` line, with `committed: false`:
   - not requested — `reason: "not requested"`;
   - Stage 5 validate not green, or Stage 5.7 ran and left an unresolved HIGH finding;
   - `pipeline.tasks.writer` is `"orchestrator"` — print `commit: skipped (the lane runner commits)`.

   Otherwise commit exactly the run's `files_changed` (the list step 2 reported), minus `TASKS.md`
   and anything under `.claude/`. Each path in `run.json.data.dirty_at_start` (dirty before the run)
   or marked `shared: true` blocks the commit: print `commit: refused — dirty before this run:
   <paths>`, set `reason`, and leave the tree untouched. A mixed file would carry someone else's
   edits into your commit, which is why this refuses rather than stages a subset. Then:
   `git add -- <paths>` (explicit paths only — never `-A` or `.`) and
   `git commit -m "<the one-line message from step 2>"`. Never push, branch, amend, pass
   `--no-verify`, or change git config. If a pre-commit hook fails, report its output and leave the
   tree as git left it; do not retry with a bypass. On success rewrite `handoff.json` with
   `committed: true` and `commit_sha` (`git rev-parse HEAD`). A range is one commit for the whole
   range; under `--queue` each item commits once, after it is green
   (`skills/sdlc/templates/queue-mode.md`).
