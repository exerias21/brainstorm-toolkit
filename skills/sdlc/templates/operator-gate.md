# Operator gate — advisor pass before any operator question

Loaded only when `pipeline.question_advisor.enabled` is `true`. Sub-agents never ask the
operator: they return draft questions to the orchestrator, which runs this protocol.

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
   the paths of `DECISIONS.md` and `TASKS.md`. It returns `{dropped, ask}`. If a pinned draft
   comes back in `dropped`, move it back to `ask` with its answer as the recommendation.
4. **Record.** Pipe the advisor's JSON straight into `bash scripts/question-advice.sh approve`
   (it reads `ask`; a bare list of questions also works). It merges a timestamped hash of each
   question into the ledger the ask-gate hook compares against, keeping other sessions' entries.
5. **Show the drops, then ask.** In the same message as the round's questions, list every
   dropped question in one line each: the question, the reason and the answer with its
   `file:line`, so the operator can reopen one. A drop recorded only in a log is a question the
   operator never learns was skipped. Then ask exactly the `ask` texts, unchanged. A reworded
   question is a new question and the hook denies it: re-run steps 3–4.

Limits: the gate covers the question tool only, not a question typed as plain text. The file
`.claude/pipeline/_advice/off` bypasses the hook. With no hook (Copilot, Codex, or `gate` off)
this protocol is the whole control.
