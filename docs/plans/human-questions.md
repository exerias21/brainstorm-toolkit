# HUMAN.md: the open-question log

## Direction

A question only the operator can answer gets lost today. If it is asked in a dialog, the dialog can
sit for hours and hide tick messages. If it is typed as text, it scrolls away. If it waits as a
`_manual_` TASKS row, nobody is prompted to answer it. bdt already keeps a `HUMAN.md` by hand, and
`/session-handoff` reads "the project's questions file (e.g. `HUMAN.md`)", but the toolkit never
creates one or says what goes in it.

Operator rulings (2026-12-06):

- every question that survives the advisor pass (`operator-gate.md`, `question-advisor`) is
  logged to `HUMAN.md` first;
- an interactive session also asks it right away; an unattended tick or runner only logs it, plus
  an inbox line, and never opens a dialog;
- a few times a day, the session watching the loop sweeps the open entries, re-checks them, and
  asks the operator the rest in one batch;
- an answer moves to `DECISIONS.md` through `record-decision.sh`, and the entry leaves
  `HUMAN.md`, so `HUMAN.md` holds open questions only and the advisor finds the answer next time.

### Conventions & reuse

- One script owns the file, as `record-decision.sh` owns `DECISIONS.md` and `close-tasks.sh` owns
  `TASKS.md`: markdown is the contract, a `json` subcommand is the view, writes are locked and
  idempotent on the question text (normalised the way `question-advice.sh` hashes it).
- `operator-gate.md` is the one protocol every asker already runs; logging is a new step in it,
  not a second protocol.
- `record-decision.sh add` is the only path an answer takes into `DECISIONS.md`.
- Onboarding creates `HUMAN.md` beside `DECISIONS.md` (`init`, never overwriting).
- Gotchas: no bare `python3` in shipped prose or hooks; scripts under `scripts/` are run live by
  bdt, so edit a copy and `mv` it over.

### Implementation Steps

#### Phase 1 — The file and its script

1. **`scripts/human-questions.sh`.** Bash with an embedded Python core, interpreter resolved the
   way `record-decision.sh` does (never a bare `python3`); `--file` defaults to `HUMAN.md` at the
   repo root. Read with BOM stripped and CR tolerated; write UTF-8, LF, atomically (temp +
   rename) under a `mkdir` lock beside the file, so concurrent `add` calls from lanes and ticks
   never lose an entry. Subcommands:
   - `init`: header-only file; an existing file (bdt's hand-kept one) is never touched.
   - `add --question Q [--recommend R] [--context C] [--source S]`: idempotent on the question
     normalised the way `question-advice.sh` normalises (BOM, NFKC, whitespace, casefold); prints
     `{id, added}`. Ids are stable `Q<N>`, the next free number.
   - `list [--json]`: open entries only. Lines that are not `## Q<N>` entries (a hand-kept file)
     are kept as they are and ignored by the parser.
   - `answer --id QN --answer A [--why W]`: first `record-decision.sh add` (title = the question,
     why = the answer plus W, evidence = "operator answer <UTC date>, HUMAN.md QN"), then remove the
     entry; a decision that already exists still removes the entry. `--answer yes|go` records the
     entry's recommendation.
   - `close --id QN --reason R --source S`: answered elsewhere (the sweep's advisor found it);
     recorded as a decision with the source as evidence, then removed.
   - `due --hours N [--mark]`: deterministic sweep timing. Prints `{due, open, oldest_hours}` from
     `.claude/parallel/human-sweep.stamp`; `--mark` writes the stamp.
   Entry shape: `## Q<N> — <question>` then `- asked: <UTC ISO>`, `- source:`, `- recommend:`,
   `- context:` lines. Effort: M. Proof: `test-hooks.sh` cases for every subcommand, dedup of a
   whitespace-variant and em-dash question, a CRLF/BOM file, `init` leaving a hand-kept file
   byte-identical, `answer yes` recording the recommendation, `answer` order (decision first), and
   `due` before and after `--mark`.
2. **Onboarding and setup.** `setup.sh` step 6 and `repo-onboarding` (contract-file lists, the
   creation step beside `DECISIONS.md`, the files-written report, the description within budget)
   run `human-questions.sh init`. `templates/AGENTS.md.template` gains one line: operator questions
   go to `HUMAN.md` through the script. This repo's `.gitignore` lists `HUMAN.md` beside
   `DECISIONS.md`; consumers commit it. Effort: S.

#### Phase 2 — Log, ask, sweep

3. **The advisor runs by default, and survivors are logged.** `pipeline.question_advisor.enabled`
   defaults to `true` (operator ruling); `false` still turns it off, and then questions are logged
   without the advisor. Every caller's gate sentence (canonical `sdlc`, `brainstorm`,
   `orchestrate-parallel-agents`, and the Copilot/Codex overlays) changes to match, by hand.
   `operator-gate.md` gains a step after "Record": `human-questions.sh add` for each `ask` text,
   verbatim (the ask-gate hook compares hashes, so the logged text is the asked text). Then:
   interactive sessions ask now and record each reply with `answer`; unattended runs (the tick,
   runners) log only and write one inbox line `<UTC HH:MM> question Q<N> logged`, never a dialog.
   Step 3 of the gate passes `HUMAN.md` to the advisor beside `DECISIONS.md` and `TASKS.md`.
   `agents/question-advisor.md` reads `HUMAN.md`: a draft matching an open entry is dropped with
   reason "already open as Q<N>", so it is never logged or asked twice. `references/tick-prompt.md`
   (its question row and its open-question count) and `references/overseer.md` section 2 replace
   the "_manual_ row per question" with the `HUMAN.md` entry; `_manual_` rows keep their other
   uses. `skills/session-handoff/SKILL.md` names `HUMAN.md` and `human-questions.sh list`.
   Effort: M.
4. **The sweep (Claude overseer only).** `references/overseer.md`: at an inbox read, run
   `human-questions.sh due --hours <pipeline.human.sweep_hours, default 4>`; when due, run the
   advisor over the open entries (resolve `models.question_advisor` and print the model line, as
   the gate does), `close` what it answers with the source, then ask the rest in one plain-text
   batch: each line `Q<N>: <question> -> recommend: <R>`, ending `reply "Q3 yes, Q5 <answer>" or
   "yes to all"`, plus a push. Map replies by `Q<N>` id; "yes to all" accepts every
   recommendation; an unclear or skipped reply leaves the entry open. Then `due --mark`. Copilot
   and Codex have no overseer, so the sweep is Claude-only. Effort: M.
5. **No session watching.** The tick runs `due` and, when open entries are older than the sweep
   interval, adds one inbox line `N questions waiting in HUMAN.md` plus a push (once per interval,
   by `--mark`). Effort: S.
6. **Config and docs.** `pipeline.human.sweep_hours` (default 4) and the new
   `pipeline.question_advisor.enabled` default in `templates/project.json.example` and
   `docs/CONFIG.md`; README's script list. Ships in 0.23.0 (no further bump). Effort: S.

### Cross-Module Touchpoints

- `/session-handoff` already lists open `HUMAN.md` entries; name the file there instead of "e.g.".
- `/sdlc-status` could show an open-question count on its Pipeline line (not in scope).
- `question-advisor` reads `HUMAN.md` as well as `DECISIONS.md`, so an open duplicate is merged
  rather than asked twice.

### Open Questions

Resolved by the operator (2026-12-06):

- No interactive session (cron only): the tick adds an inbox line plus a push; the batch waits for a
  session.
- A bare "yes" / "go" records the recommendation as the answer.
- Sweep every 4 hours by default, configurable by `pipeline.human.sweep_hours`.
