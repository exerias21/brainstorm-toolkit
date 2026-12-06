# Operator gate — advisor pass before any operator question

Loaded unless `pipeline.question_advisor.enabled` is `false` (default on); when it is `false`, skip
steps 2-4 and log the drafts as they are. Sub-agents never ask the operator: they return draft
questions to the orchestrator, which runs this protocol.

1. **Draft** every question you were about to ask, as text. Do not ask yet. Mark a draft
   `pinned` when the operator asked for that question by name (the seed or a message says to ask
   it, or to put it to them): the advisor may annotate a pinned question but never drop it.
2. **Gather `measure_first`.** `pipeline.question_advisor.measure_first` lists files the advisor
   reads, or commands you run now and pass in as output (the advisor has no Bash). Skip when empty.
3. **Dispatch the advisor.** Resolve `models.question_advisor` (default `sonnet`, then
   `models.cap`) per `skills/sdlc/templates/models.md`; print
   `model: question_advisor=<tier> (cap: <cap|none>)`; dispatch
   `brainstorm-toolkit:question-advisor` (bare `question-advisor` when vendored) with an
   explicit `model`. Pass the drafts with their `pinned` marks, the `measure_first` output and
   the paths of `DECISIONS.md`, `HUMAN.md` and `TASKS.md`. It returns `{dropped, ask}`. If a pinned draft
   comes back in `dropped`, move it back to `ask` with its answer as the recommendation.
4. **Record.** Pipe the advisor's JSON straight into `bash scripts/question-advice.sh approve`
   (it reads `ask`; a bare list of questions also works). It merges a timestamped hash of each
   question into the ledger the ask-gate hook compares against, keeping other sessions' entries.
5. **Log.** Run `bash scripts/human-questions.sh add --question "<text>" --recommend "<recommended option>"`
   for each `ask` text, verbatim: the ask-gate hook compares hashes, so the logged text is the asked
   text. An entry already open is returned, not duplicated. Note each `Q<N>`.
6. **Show the drops, then ask.** In the same message as the round's questions, list every
   dropped question in one line each: the question, the reason and the answer with its
   `file:line`, so the operator can reopen one. A drop recorded only in a log is a question the
   operator never learns was skipped. Then ask exactly the `ask` texts, unchanged, and record each
   reply with `bash scripts/human-questions.sh answer --id Q<N> --answer "<reply>"`. A reworded
   question is a new question and the hook denies it: re-run steps 3–5.
   An unattended run (the tick, a runner) never asks: it stops after step 5 and appends
   `<UTC HH:MM> question Q<N> logged` to `.claude/parallel/overseer-inbox.md`. Never open a dialog.

Limits: the gate covers the question tool only, not a question typed as plain text. The file
`.claude/pipeline/_advice/off` bypasses the hook. With no hook (Copilot, Codex, or `gate` off)
this protocol is the whole control.
