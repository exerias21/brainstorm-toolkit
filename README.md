# brainstorm-toolkit

Cross-tool plugin for **Claude Code, GitHub Copilot and Codex**: focused, low-token skills for brainstorming, SDLC, eval-driven development, and repo onboarding. Single AGENTS.md and TASKS.md contract so both agents work from the same source of truth.

## Why this exists

Most AI-agent task systems bolt on heavyweight task databases, multi-agent orchestrators, and inline templates that balloon every command to hundreds of lines. brainstorm-toolkit goes the other direction:

- **One skill = one SKILL.md file**, deliberately short. The pipeline's shared stage bodies live once in `skills/sdlc/templates/`, and a stage that self-skips never opens the template it is skipping: a flag nobody passed costs nothing.
- **Markdown-native contracts.** `AGENTS.md`, `TASKS.md`, `GOTCHAS.md` and `.claude/project.json`. Claude Code, GitHub Copilot, Cursor and friends all read the same files.
- **No central registry**, no dual persistence, no ralph-loop autonomous runners by default. `/sdlc` is the heaviest thing in here and it's still one file plus the templates for the stages a given run actually reaches. (Unattended looping exists but is strictly opt-in: `scripts/loop-runner.sh` only runs when you invoke it, and self-advancing requires setting `pipeline.loop.auto_continue: true`, which is off out of the box and never chains a `confirm` action.)

## Quick setup

Five steps from nothing to a first validated change. Details for each are further down.

1. **Install** (pick one; [Install](#install) has the trade-offs):
   ```bash
   # Claude Code plugin
   /plugin marketplace add exerias21/brainstorm-toolkit
   /plugin install brainstorm-toolkit

   # or file-based, for Copilot / Codex / all three
   git clone https://github.com/exerias21/brainstorm-toolkit.git ~/brainstorm-toolkit
   bash ~/brainstorm-toolkit/setup.sh --target . --tools both
   ```
   Add the six opt-in skills with `/plugin install brainstorm-toolkit-extras` or `--extras`.
2. **Onboard the repo once:** run `/repo-onboarding`. It scans the code, asks what detection
   can't decide (models, review stage, what git ignores), and writes `AGENTS.md`, `TASKS.md`,
   `.claude/project.json` and `GOTCHAS.md`. Every `project.json` key is optional.
3. **Plan, then build in a fresh session:** `/brainstorm <idea>` writes a plan and tagged
   `TASKS.md` rows; start a new session and run `/sdlc <plan>`. It hands back a validated
   working tree and commits only if you pass `--commit`. For a small, bounded change use `/task <description>`.
4. **Check where things stand:** `/sdlc-status` shows the queue, the active task and any
   stalled run.
5. **Optional, parallel agents (Claude Code):** run `/repo-onboarding --parallel` once. It asks
   about `pipeline.parallel.*` (`lane_setup`, `fast_test_command`, `gate_command`,
   `runner.allowed_tools`), writes `.worktreeinclude` and gitignores `.claude/parallel/`, then
   proves the setup with `bash scripts/lanes.sh doctor` in a throwaway lane. Then run
   `/orchestrate-parallel-agents`. Its `references/lanes-and-hooks.md` explains each setting.

## Skills

| Skill | Applies to | Use for |
|---|---|---|
| `README.md` | Claude + Copilot + Codex | Print every installed skill + the typical chains. The always-current view; `CHEATSHEET.md` is the printable companion. |
| `/brainstorm` | Claude + Copilot + Codex † | Conversational feature ideation with lens-divergent wildcards (no Plan mode; linear on Copilot) |
| `/brainstorm-team` (extras) | Claude + Copilot + Codex † | 6-agent team for competitive + product research incl. a lateral-thinking agent (sequential on Copilot) |
| `/task` | Claude + Copilot + Codex | Create one bounded task and execute it with TDD on the current branch. No flags, always TDD |
| `/sdlc` | Claude + Copilot + Codex † | The full pipeline, ending in a validated working tree you commit yourself. [Details below.](#the-pipeline-sdlc) |
| `/sdlc-status` | Claude + Copilot + Codex | Readout **and** recommendation: task counts, the active task, any stalled pipeline run, then one recommended next command. Read-only. |
| `/session-handoff` | Claude + Copilot + Codex | Hand-off for a session about to be cleared: every claim re-measured from git, TASKS.md, lanes, runners and leases; `--review` adds a measured look at how the work was driven. |
| `/repo-onboarding` | Claude + Copilot + Codex | Generate AGENTS.md + TASKS.md + project.json + GOTCHAS.md |
| `/code-tour` (extras) | Claude + Copilot + Codex | Turn a codebase into teaching material: why-focused docstrings plus a guided reading path (`TOUR.md`) with exercises. |
| `/docstring-sync` (extras) | Claude + Copilot + Codex | Repair docstrings and comments that drifted from their code: stale claims, param/return mismatches, placeholder stubs, and rotted pointers to plan files or tickets. Deterministic checks find everything; you review the diff. Never commits. |
| `/repo-health` | Claude + Copilot + Codex | Read-only hygiene sweep (dead code + tests + deps + secrets + gotchas-currency + rules drift); prints a scored report and the highest-impact next command. `--hunt [<area>]` hunts bugs and files `_bug_` rows instead. |
| `/test-check` (extras) | Claude + Copilot + Codex | Run configured tests + log audit after changes (one-shot, no fix loop) |
| `/test-check --loop` (extras) | Claude + Copilot + Codex † | Run e2e/browser tests in a fix loop with flaky-test guard (dispatches `e2e-test-runner` agent on Claude, inline on Copilot). Reach for this instead of hand-composing a Playwright agent fan-out; it fixes what it finds. |
| `/gotcha` | Claude + Copilot + Codex | View/append project pitfalls. Auto-drafted at loop-exit by `/task`, `/sdlc` on real traps (objective trigger), and injected at `/brainstorm` start |
| `/dead-code-review` (extras) | Claude + Copilot + Codex † | Parallel dead-code / dead-doc / stale-plan scan with before-and-after test verification (sequential on Copilot). This is the built-in answer to "launch a few agents and clean up everything no longer needed". |
| `/orchestrate-parallel-agents` | Claude only | Run several coding agents on one repo without merge chaos: "when not to parallelise" first, then one git worktree per writer (`scripts/lanes.sh`), briefs with owned and forbidden paths, a verifier per 2-4 workers, expiring leases for shared resources (`scripts/lease.sh`), managed headless runners that resume and rotate (`scripts/runner.sh`), and one serial merge queue (`scripts/merge-queue.sh`). |
| `/plan-html` (extras) | Claude + Copilot + Codex | Render any markdown plan as a self-contained, shareable HTML page (embedded CSS, zero JS, native `<details>` collapsibles, light/dark mode). Opt-in: pass the plan file as the argument; no auto-emit. Use to share plans with stakeholders or scroll-engage long plans in a browser. |

Rows marked *(extras)* are opt-in: a default install carries the nine core skills and skips them (see [Extras](#extras-opt-in)). All skills run on all three tools except `/orchestrate-parallel-agents`, which depends on Claude Code subagents and `claude -p` (its four scripts are plain shell and work anywhere). † marks skills with a Copilot-optimized overlay at `copilot/skills/<name>/` that runs the same stages sequentially (no parallel sub-agents or Plan mode) because Copilot's VS Code agent mode doesn't yet support those primitives; when it does, overlays will be upgraded. Codex shares those constraints, so `setup.sh` installs the Copilot overlay for Codex too (a Codex-specific override at `codex/skills/<name>/` wins when one exists; today `/sdlc`). Skills without a † rely only on file I/O + test runners and run identically on all three tools.

## Extras (opt-in)

A second plugin, `brainstorm-toolkit-extras`, holds six skills that a usage audit found most
sessions never launch: `/brainstorm-team`, `/code-tour`, `/docstring-sync`, `/test-check`,
`/dead-code-review` and `/plan-html`. They are kept out of the default install so their
descriptions do not load into every session. Nothing is lost: each is one flag away. Each
description set has its own budget (7,500 / 550 / 600 characters), measured separately.

```bash
# In Claude Code:
/plugin marketplace add exerias21/brainstorm-toolkit
/plugin install brainstorm-toolkit-extras
```

Or with `setup.sh`, alongside a normal install:

```bash
bash ~/brainstorm-toolkit/setup.sh --target . --tools both --extras
```

`--extras` installs `extras/skills/*` the way the core loop installs `skills/*` (routing,
overlays, portable-frontmatter stripping) into the same `.claude/skills/`, `.github/skills/` and
`.agents/skills/` trees. Re-running `setup.sh` without the flag removes the extras skills an
earlier `--extras` run installed. `scripts/sync-global.sh --extras` does the same for the shell
install.

## The pipeline: `/sdlc`

`/sdlc` is the heaviest thing in the toolkit and the reason most of the rest exists.

```
0 resolve input + scope gate
  → 1.5 sanity → 2 implement → 3 evals → 5 validate (+ fix loop)
  → [5.7 review → 5.8 fix] → [5.9 cleanup] → 6 hand-off → 7 report
```

Brackets are opt-in. Stage 3 runs only with `eval.runner` and is skipped in skill repos.

**It does no git writes unless you pass `--commit` (or set `pipeline.handoff.commit`); even then it is one local commit, never a push.** No branch, no push, no PR, at any stage. By default it hands back a
validated working tree and a one-line suggested commit message; you decide what to commit and when.
That is the whole design: full pipeline discipline on work you still review yourself, which is
what makes it safe to point at a branch that already has an open PR.

**What it takes.** A plan file, a task id, a task range (`1-5`), or a plain description.

**What each stage does:**

| Stage | What happens |
|---|---|
| 0 Resolve + scope gate | Reads the plan and its tagged `TASKS.md` rows. For a plan file it takes the **lowest open plan phase** and parks the rest, leaving a resume sentinel so the next run picks up the following phase. |
| 1.5 Sanity | Pre-flight over the plan (`paths`, `completeness`, `gotchas` focuses). Auto-patches the plan, or stops on a blocker before any code is written. |
| 2 Implement | One agent, or an automatic split into per-lane agents plus a converge step for a large multi-surface plan. Model: `models.implement`. |
| 3 Evals | Only with `eval.runner` configured; skipped silently otherwise. |
| 5 Validate | The Haiku `test-runner` agent runs the suites; a plan-conformance check covers requirements and flow; a deterministic **plan-reference scan** over added code lines flags plan or task references written into code. Failures go through the shared 3-iteration fix loop. |
| 5.7 / 5.8 Review, fix | Opt-in via `pipeline.review_fix.enabled`. Lens reviewers run on `models.code_review`; only `auto_fixable` findings are fixed. |
| 5.9 Cleanup | Opt-in quality pass. |
| 6 Hand-off | Secret scan, diff, a suggested commit message (with a `Co-Authored-By` trailer only when `coauthor_trailer` is `true`), `TASKS.md` close-out through `scripts/close-tasks.sh` (`pipeline.tasks.close_in_place` keeps closed rows on their lines), regenerated `ACTION_ITEMS.md` when action items are enabled, a decisions log, and gotcha capture with the `Next:` seam. |
| 7 Report | Files changed, suggested commit message, validation verdicts, the `tasks: N closed` line, and anything left open. The commit sha ("not pushed"), or a note that nothing was committed. |

**Flags:**

| Flag | Effect |
|---|---|
| `--resume` | Pick up a paused or failed prior run from its state envelope, keyed on the resolved slug |
| `--queue [N]` | Attended backlog loop: works pending `TASKS.md` rows by priority (from the now wave when action items are enabled), re-scans between items so work added mid-run joins, and parks on anything paused or on an empty now wave. Git writes follow `--commit` only |
| `--no-scope-gate` | Run the whole plan in one go instead of its lowest open phase |
| `--no-review` | Force the review stage off for this run, whatever the config says |
| `--cleanup` / `--no-cleanup` | Force the cleanup stage on or off for this run |
| `--commit` / `--no-commit` | Make one local commit of this run's own files after a green run (or not); the default is `pipeline.handoff.commit` (off). Never pushes; `--no-commit` always wins |

**No flag picks a model.** Every tier is a key in `.claude/project.json`: `models.implement`
for the implementer, `models.code_review` for the reviewer, one key per role. The recommended
pairing is Sonnet implements, Opus reviews (`pipeline.review_fix.enabled: true` plus
`models.code_review: "opus"`). See [docs/CONFIG.md](docs/CONFIG.md).

The adversarial review stage is **off unless you turn it on**, and warn-only on surviving
findings rather than blocking the hand-off, matching its warn-only secret scan. See the case
study below for why it exists.

## Typical workflow

```mermaid
flowchart LR
    A[/repo-onboarding/]:::setup --> B[AGENTS.md + TASKS.md<br/>project.json + GOTCHAS.md<br/>optional ACTION_ITEMS.md]
    B --> C[/brainstorm/]
    B --> D[/task/]
    C --> F[plan + tagged TASKS.md rows]
    D --> H[inline TDD]
    F --> I[/sdlc {plan}<br/>fresh session/]:::core
    H --> J[you commit]
    I --> J
    J --> K[PR + merge]
    S[/sdlc-status/<br/>queue, waves, --reconcile] -.-> I

    subgraph "Anytime, in parallel"
      N[/repo-health/<br/>scored sweep]
      P[/dead-code-review/<br/>deeper hygiene]
      Q[/gotcha/<br/>capture pitfall]
    end

    classDef setup fill:#e8e8ff,stroke:#5555aa
    classDef core fill:#e0ffe0,stroke:#338833
```

A skill repo (one with `.claude-plugin/marketplace.json` at its root) writes plans to
`docs/plans/` instead of `plans/`, same detection `/sdlc` itself uses for skill-repo mode.

Or in plain text:

```
   /repo-onboarding                (once per repo)
          │
          ▼
   AGENTS.md + TASKS.md + project.json + GOTCHAS.md   (+ optional ACTION_ITEMS.md)
          │
          ├──► /brainstorm   ──► plan file + tagged TASKS.md rows
          │                          │   (new session)
          │                          ▼
          ├──► /task         ──► TDD inline ──┬──► you commit ──► PR
          │                                   │
          └──► /sdlc <plan>  ──► full ────────┘
                    scope gate → sanity → implement → evals → validate
                    → [review → fix] → hand-off
                    (no git writes unless `--commit`; it hands you a validated tree)

   Anytime:
     /sdlc-status   — queue readout, waves line, --reconcile for drift
     /repo-health   — scored hygiene sweep
     /gotcha        — capture a pitfall
```

The recommended habit: brainstorm in one session, then run `/sdlc <plan>` in a fresh one, so
the pipeline starts from the plan on disk rather than from a long conversation. Flow tracing
happens inside Stage 5's plan check.

## The backlog: TASKS.md, tags and ACTION_ITEMS.md

`TASKS.md` is the only backlog. `/sdlc-status`, the `--queue` loop and the Stop hooks all read
it, and it outlives any session. Rows carry optional italic tags in their trailer (after the
last ` — `):

| Tag | Meaning |
|---|---|
| `_plan: <slug>_` | Which plan the row belongs to; the key Stage 6 closes on |
| `_phase: <N>_` | Groups a plan's rows so one phase can run and close as a unit |
| `_manual_` | Only a human can do it; the pipeline never takes it |
| `_bug_` | A bug row; its `(P0)`-`(P3)` priority is the severity, and `waves` lists it first in its lane |
| `_followup_` | Deliberately left open after its plan finished |
| `_after: <plan>[:<phase>]_` | Wait until that plan (phase) is done |
| `_conflicts: <plan>[:<phase>]_` | Never run in the same wave as that plan (phase) |
| `_lane: <name>_` | The lane the row is filed under; one active row per lane |

`scripts/close-tasks.sh` is the one script that reads and writes those rows:

- `rows --plan <slug>`: read-only lookup of every row tagged to a plan, in any state.
- `close`: flip claimed rows to done; `--in-place` flips them to `[x]` where they stand instead of moving them to `## Done`.
- `reconcile`: report drift between `TASKS.md` and the pipeline envelopes; `--apply` repairs it after one confirmation.
- `board`: read-only JSON export of rows, runs and plans with no row. Schema in [docs/BOARD-JSON.md](docs/BOARD-JSON.md).
- `waves`: group open rows by lane into `now`, `next` and `later` (with why each later row waits); `--gate` prints whether action items are on, `--write <file>` renders the file.
- `tag`: the only writer of `_after:` / `_conflicts:` / `_lane:`; adds or removes one tag on one open row, and `--evidence` requires a verbatim plan quote before it writes.

`ACTION_ITEMS.md` is the generated view of the waves: what can run now, what becomes ready
next, what is waiting, grouped by lane. Never hand-edit it; edit `TASKS.md` and it regenerates
at hand-off. A hand-written file of that name is never overwritten and never switches the
feature on. Opt in with `pipeline.action_items.enabled: true`, or by having a generated file
(its first line is the generated banner) already in place; `enabled: false` always vetoes. When
it is on, `--queue` selects from the now wave and `/sdlc-status` prints a one-line summary.

## Install

### Option A: Claude Code plugin

If you use the Claude Code plugin system, add this repo as a marketplace source or install directly:

```bash
# In Claude Code:
/plugin marketplace add exerias21/brainstorm-toolkit
/plugin install brainstorm-toolkit
```

**This ships skills + agents + hooks.** A plugin-only install has no repo-local `scripts/`, so
the skills resolve `scripts/close-tasks.sh`, `plan-refs.sh` and the rest from the plugin root
instead (repo-local copy first, then the plugin root, then `~/.claude/brainstorm-toolkit/`).
`protect-tests.sh` and `record-decision.sh` follow the same lookup.

`setup.sh` has no flag to skip skills — `--no-hooks` only skips hook installation, not the
skills/agents steps — so running it on top of a plugin install re-registers every skill a
second time (once from the plugin, once as files under `.claude/skills/<name>/`). Pick one
path for skills:

- **Stay on the plugin** (this option), or pin a repo-local copy of the scripts without going
  through `setup.sh`: `cp -r <plugin-checkout>/scripts ./scripts`
  (skip `scripts/ci/` and `scripts/sync-global.sh` — those are plugin-repo-only tooling with no
  use in a consumer).
- **Skip the plugin** and use `setup.sh` (Option B below) for everything instead — skills,
  agents, scripts, and hooks in one pass.

### Option B: `setup.sh` (Claude, Copilot, or both)

For Copilot users, or if you prefer file-based installs:

```bash
# Clone this repo once, anywhere
git clone https://github.com/exerias21/brainstorm-toolkit.git ~/brainstorm-toolkit

# Inside any target repo:
bash ~/brainstorm-toolkit/setup.sh --target . --tools both
```

`setup.sh` copies:

- `skills/*` → `<target>/.claude/skills/<name>/` (Claude), `<target>/.github/skills/<name>/` (Copilot), and `<target>/.agents/skills/<name>/` (Codex), for skills whose `metadata.brainstorm-toolkit-applies-to` includes that tool. When a Copilot-optimized override exists in `copilot/skills/<name>/`, that version is installed for Copilot instead of the canonical one; Codex prefers a `codex/skills/<name>/` override, then the Copilot overlay, then the canonical. The full skill directory is copied so bundled scripts, assets, and references stay available.
- Some Copilot-distributed skills are intentionally **manual-only** and set `disable-model-invocation: true`, which keeps them available as slash commands without making them auto-load on semantic matching.
- Legacy `.github/prompts/*.prompt.md` files from older installs are removed during Copilot installs so the workspace stops advertising prompt-file shims.
- `agents/*` → `<target>/.claude/agents/` (Claude-only helper agents, including `question-advisor` and `next-work-advisor`; VS Code can also discover Claude-format agents from `.claude/agents/` when needed).
- `scripts/*` → `<target>/scripts/`, except `scripts/ci/` and `scripts/sync-global.sh` (plugin-repo-only tooling with no use in a consumer — excluded from the copy itself, so a consumer's own pre-existing `scripts/ci/` is never touched).
- `.gitignore` gains only the toolkit's pure **machine-state** paths, unconditionally:
  `.claude/pipeline/`, `.claude/.next-action`, `.claude/.auto-continue-hops`,
  `.claude/.stop-gate-hops`, and `ACTION_ITEMS.md` (derived from `TASKS.md`). These are run-local scratch, never useful in history, regardless
  of team choice. Idempotent: re-running never duplicates a line. `setup.sh` deliberately does
  **not** decide whether `.claude/project.json`, `TASKS.md` or `plans/` are ignored — that is a
  genuine team choice (shared contract vs. personal working file), and `/repo-onboarding`'s
  Step 3 "What should git ignore?" question is where it gets made (default: all three ignored).
  `.claude/project.json.example` stays **tracked** as the bootstrap template (the pattern
  matches the exact filename, not the `.example` sibling), as do `.claude/settings.json`,
  `AGENTS.md` and `GOTCHAS.md`. Ignoring these does not break the cross-tool contract: Copilot
  and Codex read them off disk, and `.gitignore` governs sharing, not reading.
- `templates/AGENTS.md.template` → `<target>/AGENTS.md` if missing. `CLAUDE.md` is written as a **copy** of `AGENTS.md` (setup.sh never symlinks; WSL/NTFS and Windows git handle symlinks poorly); keep the two in sync.
- `templates/TASKS.md.template` → `<target>/TASKS.md` if missing.
- `templates/CHEATSHEET.md.template` → `<target>/CHEATSHEET.md` if missing. This is the printable companion to `README.md`; once present, setup leaves user edits alone.
- `templates/project.json.example` → `<target>/.claude/project.json.example` (left for you to rename and edit).

It also wires these hooks (skip with `--no-hooks`; the Claude-plugin install in Option A gets them automatically):

- a **Stop** hook running `scripts/hooks/next-action.sh`, which surfaces the `.next-action` seam as `Next: <command>` (Claude `.claude/settings.json`, Copilot `.github/hooks/`, Codex `.codex/hooks.json`);
- a **model-cap** hook running `scripts/hooks/enforce-model-cap.sh` on Claude's `PreToolUse` for the Agent tool. Inert until `.claude/project.json` sets `pipeline.enforce_cap: true`; then a sub-agent dispatch above `models.cap` is rewritten to the cap (reviewer dispatches, prefixed `review:`, are exempt) and you see each rewrite as a system message. Makes the cap deterministic instead of prose-enforced.
- an **ask-gate** hook running `scripts/hooks/ask-gate.sh` on Claude's `PreToolUse` for the question tool (`AskUserQuestion`). Inert until `.claude/project.json` sets `pipeline.question_advisor.gate: true`; then a question the `question-advisor` agent did not approve (recorded by `scripts/question-advice.sh approve`) is denied. Covers the question tool only, not a question typed as plain text, and the file `.claude/pipeline/_advice/off` lets everything through. With `pipeline.question_advisor.enabled: true` alone, `skills/sdlc/templates/operator-gate.md` is the whole control (the only one on Copilot and Codex).
- a **reseed** hook running `scripts/hooks/reseed-context.sh`, wired as Claude `SessionStart` (matcher `compact|clear`; a second `startup|clear` entry runs `overseer-handoff.sh`, which carries an overseer session's name across a rotation) and Codex `PostCompact`. It re-points the session at the loop's on-disk state after a compaction, so long `--queue` runs survive auto-compaction. Merged into existing hook config with `jq` and deduped by command string, so re-running is idempotent; without `jq` installed setup skips it and prints the entry to add by hand.
- a **stop-gate** hook running `scripts/hooks/stop-gate.sh` on Claude and Codex `Stop` (Copilot gets no wiring). Inert until `.claude/project.json` sets `pipeline.stop_gate: "tests"`; then, while an `/sdlc` run's envelope is `in_progress`, a red `test.unit` blocks the Stop event (`decision: block`) instead of letting the run hand off silently red, bounded by `pipeline.loop.max_hops` consecutive failures. Stands down (no output) for `stop_hook_active` or a pending `.next-action` sentinel so it is never a second blocker — see `docs/SEAM.md`.
- a **cost-report** hook running `scripts/hooks/run-cost-report.sh` on Claude `Stop` (and Codex `Stop`). When an `/sdlc` run reaches a terminal state (complete/failed/paused) it prints turns, average and peak context, cache-read total and a rough spend figure — once per run, as a `systemMessage`, so it costs zero model tokens. Silence it with `pipeline.context.cost_report: "off"`.

Re-running `setup.sh` is safe: it skips existing files unless you pass `--force`. Install only for one tool with `--tools claude` or `--tools copilot`.

### Option C: `sync-global.sh` (user-scope, no plugin, no marketplace)

Options A and B install **per repo** (or via the plugin). Option C installs **once, globally, from
a checkout**, for machines where the plugin route isn't available or wanted: an org policy that
sets `disableSideloadFlags`, a locked-down marketplace, or one shell-managed setup shared by
Windows (Git Bash) and WSL:

```bash
git clone https://github.com/exerias21/brainstorm-toolkit.git ~/brainstorm-toolkit

bash ~/brainstorm-toolkit/scripts/sync-global.sh --dry-run   # preview, writes nothing
bash ~/brainstorm-toolkit/scripts/sync-global.sh             # apply
bash ~/brainstorm-toolkit/scripts/sync-global.sh --status    # installed vs. repo version, hooks
```

It reaches the same runtime surface as the plugin:

- every skill under `skills/` → `~/.claude/skills/<name>/`, and `agents/*` → `~/.claude/agents/`;
- a self-contained **runtime root**, `~/.claude/brainstorm-toolkit/`, holding `scripts/` (the
  `close-tasks.sh` / `plan-refs.sh` / `py.sh` / hook scripts the skills run; `scripts/ci/` and
  `sync-global.sh` itself are left out, as in `setup.sh`), `templates/`,
  `.claude-plugin/plugin.json` and an `INSTALL.json` (version, source repo and commit, install
  time, skills, hooks). Skills fall back to it when no repo-local `scripts/` exists;
- **every hook `hooks/hooks.json` declares**, merged into `~/.claude/settings.json` with the same
  events, matchers and timeouts, as quoted absolute `bash "<path>"` commands into the runtime
  root. The list is read from `hooks.json` at run time (jq, or python through `scripts/py.sh` when
  jq is absent), so it cannot drift from the plugin's; CI enforces that. On Windows the path is
  written as `C:/Users/...`, which Git Bash's `bash` accepts.

| Flag | Effect |
|---|---|
| `--dry-run` | Print every action plus a unified `settings.json` diff; write nothing |
| `--status` | Installed vs. repo version and commit, which hooks are present or missing |
| `--skills a,b,c` | Sync a subset of skills (see *token weight* below) |
| `--prune-relative-hooks` | Also drop toolkit hooks in global settings wired by a **relative** path |
| `--no-hooks` | Skip the `settings.json` wiring entirely |
| `--uninstall` | Remove the toolkit's skills, agents, runtime dir and hook entries; keep all else |
| `--repo <dir>` | Toolkit root (default: the script's own parent) |

Things worth knowing:

- **It copies, it never symlinks.** Symlinked skills and agents have known discovery bugs
  (missing from `/skills` autocomplete, "Unknown skill" at invoke, subagents not found), and a
  symlink would let a `git checkout` in the repo silently swap your live skills mid-session. The
  runtime dir is built beside the old one and swapped in, so a running session never sees a
  half-written tree. **Update = `git pull`, then re-run the script.**
- **Hooks never point into the checkout.** They point at the runtime copy, so switching branches
  in the checkout changes nothing until you re-run. `${CLAUDE_PLUGIN_ROOT}` only expands inside
  the plugin runtime, which is why the paths are written out. A re-run replaces toolkit hooks
  that point at an older path (including old installs that pointed into the checkout) instead of
  duplicating them; anything else in `settings.json` is untouched, and every write is preceded by
  a uniquely named `settings.json.bak-<timestamp>`.
- **Skill replacement is scoped per skill directory**, never against `~/.claude/skills/` as a
  whole, so unrelated user skills are never touched.
- **Token weight.** A global sync makes every skill resident in *every* repo, and several
  (`/sdlc`, `/sdlc-status`) assume the `AGENTS.md` / `.claude/project.json` contract.
  Use `--skills` to install just the ones that travel well: `/brainstorm`, `/brainstorm-team`,
  `/gotcha`, and keep the pipeline skills per repo via `setup.sh`.

Don't combine Option C with Option A: double registration discovers each skill twice and fires
every hook twice. `--status` and the install warn when the plugin is also installed. To switch from
the plugin:

```bash
claude plugin uninstall brainstorm-toolkit@brainstorm-toolkit --scope user
claude plugin marketplace remove brainstorm-toolkit
bash ~/brainstorm-toolkit/scripts/sync-global.sh
```

### Windows note

`setup.sh` is bash; run it under **WSL, Linux, or macOS**. `sync-global.sh` (Option C) also runs under Windows **Git Bash** and writes hook paths as `C:/...` for it. It writes `CLAUDE.md` as a plain copy of `AGENTS.md` (never a symlink; Windows-native git and WSL/NTFS handle symlinks inconsistently); keep the two files in sync.

## The cross-tool contract

Every consumer repo gets four shared files:

| File | Purpose | Read by |
|---|---|---|
| `AGENTS.md` | Architecture + agent conventions | Claude Code (via `CLAUDE.md` copy), Copilot, Cursor, Codex |
| `TASKS.md` | Markdown checkbox task queue | All agents, humans, GitHub UI |
| `GOTCHAS.md` | Project-specific pitfalls | `/gotcha`, `/sdlc` sanity check |
| `.claude/project.json` | Runner config (tests, logs, eval) | `/test-check`, `/sdlc` |

Every `project.json` key is optional: skills skip steps gracefully when config is missing. A repo with no `project.json` still gets useful behavior from `/brainstorm`, `/task`, `/gotcha`, etc.

## Configuration

`.claude/project.json` configures test commands, log audits, the eval runner, model tiers and
agent counts. **Every key is optional**, and a missing key means the skill skips that step
rather than guessing, so a repo with no `project.json` still works.

- **Start here: [Filling it out](docs/CONFIG.md#filling-it-out)**, a guide that gets an empty repo to a correct file: the fast path, a minimal and a recommended file, what each block answers, a worked polyglot example, common mistakes, and a one-liner that flags typos and dead keys.
- **[docs/CONFIG.md](docs/CONFIG.md):** the full key reference, plus which skill reads which key.
- **[templates/project.json.example](templates/project.json.example):** a commented starting point.
- `/repo-onboarding` writes the file for you. It walks every key in
  `project.json.example` and buckets each as detected / not applicable / unknown, so the
  proposal is exhaustive rather than whatever the heuristics happened to notice, and it
  asks about the choices detection can't make. Non-interactively (headless, CI) it takes
  the documented defaults and still writes — it never stops at an unwritten proposal.

## Cost

The fan-out is Sonnet-first by default, every tier is a `models.*` key in `.claude/project.json` (no flag), and `models.cap` is an optional ceiling you can lower. Recommended pairing: Sonnet implements, Opus reviews. A typical
`/sdlc` run costs a couple of dollars; the read-only skills cost fractions of a cent.

**[docs/COST.md](docs/COST.md)** has the per-skill table: what each one dispatches, tokens per
run, and cost per run at current list pricing.

One finding worth pulling forward, because it redirects most cost-tuning effort: on an audited
run, **81% of tokens were the orchestrator's own context**, not the sub-agent fan-out. Shell
traffic was ~53%, file bodies read into context instead of delegated ~18%, narration ~7%.
Lowering model tiers addressed the remaining 19%. Measure before you tune;
`scripts/token-audit.py` does the measuring.

## Case study: why the Review→Fix stage exists

 A `/sdlc` run reported everything green: 969→981
tests passing, flow trace 7/7 match, plan-validate 8/8, clean container logs. Three independent
adversarial review passes (a different model from the implementer, run manually) then found 6
real bugs the green suite never caught: a double-decoded URL, an hourly in-memory state reset
hammering an external API, a mis-classified recurrence rule, a stale frontend query-key
invalidation, an over-broad geo deny-list, and a missing env-var default, plus a 7th surfaced
by a live-data check. Total cost: ~240k tokens across 3 passes, each 1–6 minutes. See
`docs/REVIEW-FIX-STAGE.md` for the full write-up and the Review→Fix stage design.

## Documentation

- **[docs/CONFIG.md](docs/CONFIG.md):** every `.claude/project.json` key, and which skill reads it.
- **[docs/COST.md](docs/COST.md):** per-skill model dispatch, tokens per run, and cost per run.
- **[docs/CONVENTIONS.md](docs/CONVENTIONS.md):** naming rules for skills, stages, artifact IDs and paths, plus the migration policy for renaming one safely.
- **[docs/MODEL-AXES.md](docs/MODEL-AXES.md):** why the model-tier ceiling and the reviewer model are two independent axes, and why only one of them is capped.
- **[docs/FLOW.md](docs/FLOW.md):** one visual reference for the whole toolkit across Claude Code, Copilot, and Codex: install, the end-to-end flow diagram, the entry-skill picker, per-runtime differences, and model tiers.
- **[docs/AUTONOMOUS-DISCOVERY.md](docs/AUTONOMOUS-DISCOVERY.md):** optional pattern for running discovery skills unattended on a schedule: a watcher daemon driving the headless `claude` CLI against a job queue. Reference only, not shipped by `setup.sh`.
- **[docs/LOOP-HYGIENE.md](docs/LOOP-HYGIENE.md):** how to keep a many-hour `/sdlc --queue` or auto-continue run context-cheap. The loop can't self-compact; the lever is **batch handoff:** a fresh process every `pipeline.loop.batch_size` completed items, plus a reseed hook that re-points at the on-disk envelope after a compact/clear.
- **[docs/SEAM.md](docs/SEAM.md):** the `.claude/.next-action` contract: multi-slot, one JSON entry per line, append-and-dedup, `confirm: true` for anything that writes git history.
- **[docs/ENFORCEMENT.md](docs/ENFORCEMENT.md):** when a rule earns a hook rather than prose — four worked cases that came out differently, including why test-immutability shipped as a detector CLI instead of a `PreToolUse` preventer.
- **[docs/PROSE-FIDELITY.md](docs/PROSE-FIDELITY.md):** why prescriptive prose beats a second deterministic expression, and the case history of the deleted Workflow.
- **[docs/EVALS.md](docs/EVALS.md):** the three testing tiers (static contract checks, fixture pytest evals, headless outcome evals on a fixture repo), how to add a case, how to read the summary, and why there are no LLM graders yet.
- **[docs/BOARD-JSON.md](docs/BOARD-JSON.md):** the output contract for `scripts/close-tasks.sh board` — a read-only JSON export joining `TASKS.md` rows to pipeline envelopes, its ordering guarantees, and the schema-version rule.
- **[docs/JEV.md](docs/JEV.md):** the optional Jev (TypeSafe) judge integration — planned, not implemented — what it will do, its opt-in settings, and where the API key will and will never live.

## Supporting scripts

- **`scripts/eval-runner.py`:** runs pytest + fixture-based pipeline evals. Auto-discovers features from `evals/*/`. See `extras/skills/test-check/SKILL.md` step 6.
- **`scripts/check_docker_logs.py`:** audits logs for errors/tracebacks. Accepts `--log-command` and `--services`. Works with Docker, kubectl, journalctl, or any log source.
- **`scripts/ci/check_install_refs.py`.** CI guard: installs the toolkit into a scratch repo and fails the build if any template citation in a shipped skill does not resolve there. Runs in the `setup-roundtrip` workflow.
- **`scripts/ci/skill-eval.py`.** Tier 2 headless outcome evals: installs the toolkit into a disposable copy of `evals/skills/fixtures/mini-fastapi/`, runs one skill via `claude -p`, and grades the result with deterministic file/git/JSON assertions plus a cost-regression check against `evals/skills/baseline.json`. `--case <name>` / `--all` / `--keep-tmp` / `--update-baseline`. Costs real money — runs only via `workflow_dispatch` or the weekly cron in `.github/workflows/skill-evals.yml`, never on push or PR. See `docs/EVALS.md`.
- **`scripts/ci/check_contracts.py`.** CI guard: checks proving the prose, the config and the shipped plugin agree — every `project.json` key a skill names exists in `templates/project.json.example`; every repo-path citation resolves (and a `docs/` file a skill says to *load* is a placement error); no forbidden (rename-invalidated) phrase from `scripts/ci/forbidden-phrases.txt` survives; no sentence names the same `/command` twice; no Copilot/Codex overlay declares a Claude-only frontmatter key; no shipped line invokes a bare `python3` and every `hooks/hooks.json` command starts with an interpreter (`portable-invocation`); and `.claude-plugin/plugin.json`'s `version` moved when shipped content did. `--self-test` exercises each one against a synthetic tree. Runs in the `setup-roundtrip` workflow.
- **`scripts/validate_skills.py`:** validates skill metadata, name-to-directory alignment, and Copilot-targeted skills against Claude-only capability leakage.
- **`scripts/close-tasks.sh`:** the one place that flips a `TASKS.md` row from open to done (`close`), reports/fixes bidirectional drift against pipeline envelopes (`reconcile`), looks up every row tagged to a plan (`rows --plan <key>`, read-only — the lookup `/sdlc` Stage 0 uses instead of a hand-grep), and — read-only, no flags that write — exports the whole work state (`TASKS.md` rows joined to envelopes, plus `plans/*.md` with no row referencing them) as one JSON object (`board`), and groups the open rows into a `now` wave and a `next` wave by lane — parallel by default, ordered by plan phase and `_after:` / `_conflicts:` / `_lane:` tags, with a warning when a ready row's files are dirty in another git worktree (`waves`, read-only; `--write ACTION_ITEMS.md` renders the file), and — the only writer of those row tags — adds or removes one `_after:` / `_conflicts:` / `_lane:` tag on exactly one open row (`tag --row <needle> --add|--remove <tag>`; trailer only, never the checkbox, idempotent). See `docs/BOARD-JSON.md`.
- **`scripts/loop-runner.sh`:** batch-handoff queue runner for long backlogs. Drives `/sdlc --queue` in a **fresh headless process every `pipeline.loop.batch_size` completed items**, so context resets at a clean item boundary instead of growing all run. Batch size resolves `--queue X` flag > `pipeline.loop.batch_size` > `pipeline.loop.max_items` > 5. `--lane` is the unattended item mode for cron: per `TASKS.md` row, one lane, one fresh `/sdlc` runner that commits on its own lane branch, and one `merge-queue.sh` landing, under the `orchestrator` lease; `loop-runner.sh cron-line` prints the crontab line and installs nothing. See `docs/LOOP-HYGIENE.md`.
- **`scripts/lanes.sh`:** one git worktree and branch per writing agent. `create <name>` (branch `lane/<name>` based on the main worktree's HEAD, printed as `base=`; sibling worktree; copies the files `.worktreeinclude` lists, then runs `pipeline.parallel.lane_setup` there, e.g. a `uv sync` or `npm ci`), `setup <dir>`, `list`, `sync <name>` (rebase early; on conflict it aborts and names the files), `remove <name>` (refuses a lane with unlanded commits or uncommitted files unless `--force`). Covered by `scripts/ci/test-parallel.sh`.
  `doctor [--keep] [--threshold-min N]` proves a repo is ready before the first real lane: it opens a throwaway lane, runs `lane_setup`, times the lane test command, checks the runner allowlist, lists commit hooks without running them and suggests lease names, then removes the lane. One `doctor: <check> ok|warn|fail|skip` line per check, ending `doctor-complete: fail=<n> warn=<n>` (exit 1 on any `fail`).
- **`scripts/lease.sh`:** expiring leases for what a worktree cannot isolate (a shared database, ports, cron windows, the CPU-heavy gate): `acquire` (all-or-nothing over several resources) / `renew` / `release` / `sweep` / `list`, a flat file plus a `mkdir` lock under `.claude/parallel/`. Covered by `scripts/ci/test-parallel.sh`.
- **`scripts/merge-queue.sh`:** the one opt-in script that writes git refs (DECISIONS.md 2026-11-15). `land <lane-branch>` rebases the lane in a throwaway checkout, runs the full test command (`--test-cmd` > `pipeline.parallel.gate_command` > `test.unit`, refusing when none is set), and fast-forwards the target only by `git update-ref <ref> <new> <old>`. Uncommitted work in the target's folder blocks only when it sits on a path the lane changes (exit 6, paths named); after landing only the lane's paths are moved forward there. Never pushes; refuses on conflict and names the files. Serial through the `merge-queue` lease. Covered by `scripts/ci/test-parallel.sh` (success, target moved, conflict, failing tests).
- **`scripts/runner.sh`:** managed headless runners: `start` / `resume` / `rotate` / `status` a named `claude -p --output-format json` worker, storing its `session_id` and resuming it per task. Rotates to a fresh session with a hand-off note when the last turn's context passes `--rotate-at` (default 350k). Requires an explicit `--allowed-tools`; permission denials exit 3 for the orchestrator to take to a human (do not pipe it, or the 3 is lost). `--task <id>` tags each call with its work item and `report [--json]` totals calls, cost, context and denials by runner and by task from the `events.jsonl` files. `check-allowlist [LIST]` checks an allowlist (the configured one by default) without calling claude: exit 0 clean, 2 when a pattern can never match. State in `.claude/parallel/runners/<name>/`. Covered by `scripts/ci/test-parallel.sh` with a fake `claude`.
- **`scripts/hooks/next-action.sh`:** the Stop hook behind the `.next-action` seam. Reads the sentinel once, prints `Next: <command>`, deletes it. With `pipeline.loop.auto_continue: true` it instead **executes** a single non-`confirm` entry (`decision: block`), bounded by `pipeline.loop.max_hops`. See `docs/SEAM.md`.
- **`scripts/sync-global.sh`:** shell installer for machines without the plugin route (see *Install → Option C*). Copies every skill and agent into `~/.claude/`, installs a runtime root at `~/.claude/brainstorm-toolkit/` (scripts, templates, `INSTALL.json`) and merges every hook from `hooks/hooks.json` into `settings.json` with absolute paths. `--dry-run` previews, `--status` reports, `--uninstall` reverses. Copies rather than symlinks, so re-run it after each `git pull`.
- **`scripts/hooks/reseed-context.sh`:** installed as a Claude `SessionStart` hook (matcher `compact|clear`, plus the `startup|clear` overseer hand-off hook) and a Codex `PostCompact` hook. After a compaction or clear it re-points the orchestrator at the loop's durable on-disk state (pipeline envelope + sentinel), so auto-compaction stays lossless for a long `--queue` run.
- **`scripts/plan-refs.sh`:** deterministic detector for plan/task references written into code (`plans/<file>.md`, `TASKS.md:N`, `task-N`, brainstorm/plan slugs). `scan --base <commit> [--slug <slug>]` reads only added lines (diff plus untracked files) in code files and prints `{hits[], scanned_files}`; read-only, always exits 0. `/sdlc` Stage 5 runs it and routes every hit into the fix loop. Covered by `scripts/ci/test-hooks.sh`.
- **`scripts/protect-tests.sh`:** test-immutability detector (`arm` / `verify` / `disarm`). Records a test file's sha256 into the run envelope's `data.protected_tests` at the red stage and re-checks it at close-out, so a test silently rewritten to make the implementation pass is caught. Takes `--slug <name>` to address one envelope directly instead of falling back to the most recent in-progress one. A plain CLI, not a wired hook — a `PreToolUse` matcher is routable around via `sed -i`; see `docs/ENFORCEMENT.md`. Covered by `scripts/ci/test-hooks.sh`.
- **`scripts/hooks/run-cost-report.sh`:** Claude/Codex `Stop` hook. Prints turns, average and peak context, cache reads and a rough spend figure once per run when an `/sdlc` envelope reaches a terminal status, and persists it to `run.json.data.cost`. `systemMessage` only — zero model tokens. Off with `pipeline.context.cost_report: "off"`.
- **`scripts/record-decision.sh`:** appends a decision record from `/sdlc` Stage 6 hand-off.
- **`scripts/human-questions.sh`:** owns `HUMAN.md`, the open-question log. `add` is idempotent on the question text, `list [--json]` shows open entries, `answer` records the reply in `DECISIONS.md` through `record-decision.sh` and removes the entry, `close` does the same for a question answered elsewhere, `due --hours N [--mark]` times the sweep. `init` never touches an existing file.
- **`scripts/py.sh`:** resolves this machine's Python interpreter (`python3` / `python` / `py`, or the `python` key in `.claude/project.json`) so every shipped Python invocation works on Windows and POSIX alike. `--print` shows the resolved interpreter.
- **`scripts/token-audit.py`:** audits where a Claude Code session's tokens actually went. Reads the local transcript store (`~/.claude/projects/**`, read-only, stdlib only, no network) and reports the main-thread vs sub-agent split, per-model-tier cost, a context-drag verdict, and the most expensive sub-agents. `--check-cap sonnet` asserts no sub-agent exceeded a tier and names the reviewer axis when it is the cause.

  ```bash
  python scripts/token-audit.py --list                                  # find the session
  python scripts/token-audit.py --session <uuid> --check-cap sonnet     # full breakdown
  ```

  Use it before tuning cost; the intuitive levers are usually the wrong ones. On an audited run, **81% of tokens were the orchestrator's own context**, not the sub-agent fan-out: shell traffic ~53%, file bodies written into context instead of delegated ~18%, narration only ~7%. Lowering model tiers addressed the remaining 19%.

## Maintaining this repo

This repo is the canonical source. Consumer repos are populated by `setup.sh`; to propagate updates, re-run `setup.sh --force` in each consumer repo. There is intentionally no auto-sync.

See `AGENTS.md` for skill authoring rules (frontmatter, ceilings, contracts).

### Prose budget

Skills here are prompts, and every word is paid for on some schedule. Three
schedules, three budgets:

| What | Loads | Budget |
|---|---|---|
| Frontmatter `description` | **Every session, every runtime, always** — whether or not the skill fires | ≤550 chars each (600 ceiling); ≤7,500 chars for the whole set |
| `SKILL.md` body | When that skill triggers | ≤500 lines (the Agent Skills spec ceiling). Length is not the signal; a stage body that belongs in `templates/` is. |
| `templates/` and `references/` | When a stage actually runs — a self-skipping stage never loads its template | No fixed ceiling; add a `## Contents` TOC past ~150 lines so a partial read still shows full scope |
| `docs/` | **Never** — `setup.sh` does not install it | Unbounded. This is where design history goes. |

The always-resident row is the one with a hard external limit: Codex caps the
whole skill-discovery listing at 8,000 characters and silently shortens
descriptions from the end when it is exceeded. Measure the set, don't estimate
it.

Rationale prose that names a model failure mode stays in the skill; rationale
that records design history moves to `docs/`. The rule and its test are in
AGENTS.md under "Rationale prose — two kinds, one of which ships".
