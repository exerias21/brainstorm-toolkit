# Overseer

The overseer is the one interactive session above an unattended tick (`references/tick-prompt.md`).
It talks to the operator, answers what the tick parks, and keeps the queue fed. In a measured
36-hour run the tick never failed, yet lanes sat idle for 10 hours. The overseer was the
bottleneck: an open question dialog hid the tick's messages, it was the only session that could
refill the queue, and it asked again for permissions already given. Every rule below closes one
of those gaps.

## 1. The inbox file is the record

- The tick appends its one-line result to `.claude/parallel/overseer-inbox.md` (tick-prompt step 6).
  A message sent to your session is a copy, never the record: one that arrives while a question
  dialog is open may never show, and nothing tells you it was missed.
- Keep the number of the last line you read in `.claude/parallel/overseer-inbox.cursor`. Read
  from there at session start, after every question dialog closes, after a compaction and before
  every refill. Act on a `BLOCKED`, `LAND FAILED` or question line before anything else.
- **Question sweep.** At each inbox read run `bash scripts/human-questions.sh due --hours <pipeline.human.sweep_hours, default 4>`.
  When it prints `"due": true`: run the advisor over the open entries (`human-questions.sh list --json`;
  resolve `models.question_advisor`, print the `model:` line as the gate does; tell it these drafts ARE the
  open entries, so it checks them against `DECISIONS.md`, `TASKS.md` and the code, never against `HUMAN.md`
  itself), `close` each entry it answers
  with the source (`human-questions.sh close --id Q<N> --reason <why> --source <file:line>`), then ask the rest
  in one plain-text batch plus a push, one line per entry: `Q<N>: <question> -> recommend: <R>`, ending
  `reply "Q3 yes, Q5 <answer>" or "yes to all"`. Map replies by `Q<N>`: "yes to all" accepts every
  recommendation; an entry with no recommendation shows `-> recommend: none, answer needed` and a "yes"
  leaves it open; an unclear or skipped reply leaves its entry open. Record each with `answer`, then
  `human-questions.sh due --hours <N> --mark`. Only a Claude overseer sweeps; Copilot and Codex have none.

## 2. No question dialogs while lanes are live

- While a lane is live (RUNNING, IN REVIEW, FIX-n SENT, ACCEPTED, LANDING) or a QUEUED row can
  start, ask in plain text, plus a push notification when you have one. Never use the question
  dialog then: it blocks this session until answered, and one sat open for 9.5 hours.
- Run the advisor pass first (`skills/sdlc/templates/operator-gate.md`, the `question-advisor`
  agent) so the operator sees only questions nothing else answers.
- A question that waits on the operator is an entry in `HUMAN.md`
  (`bash scripts/human-questions.sh add --question <q> --recommend <r>`; the gate logs it), so it
  outlives the session. Record the reply with `human-questions.sh answer --id Q<N> --answer <a>`.

## 3. Standing grants

- The operator's once-for-all permissions (push when nothing is landing, keep the queue going,
  re-land a lane whose target moved) live in the decision log under `## Standing grants`: one
  dated line each, with its limits. A later dated line revokes one.
- Before asking for a permission, read that section. A grant that covers the action: act and log
  `grant <date>: <action>`. One overseer asked to push six times and skipped every push in a day
  because the grant lived only in chat.

## 4. Keep the queue fed

- The cap counts live lanes plus QUEUED rows that can start now. A QUEUED row waiting on an event
  or a decision does not hold a slot, or one parked row starves the queue.
- Keep at least `pipeline.parallel.max_writers` + 2 rows that can start, each with its brief
  written, so the tick starts the next lane without you.
- Every queue row's `row` cell names its TASKS.md row; the tick closes it at `DONE` (tick-prompt
  step 4). Rows that landed while that cell was missing: close each with
  `close-tasks.sh mark --row <needle> --state done`.
- Move `DONE` rows older than a day to `.claude/parallel/queue-archive.md`. Every tick reads
  queue.md, so a long one is paid for every hour.

## 5. What to queue next

Run this when fewer than 2 rows can start and no briefed row is waiting, or when the operator asks:

1. `bash scripts/close-tasks.sh candidates --file TASKS.md`. If open rows sit under headings other
   than Active / Pending, list them in `pipeline.tasks.open_sections` first, or the script never
   sees them.
2. Dispatch the `next-work-advisor` agent (`brainstorm-toolkit:next-work-advisor`, or bare
   `next-work-advisor` when vendored) with the candidates JSON, each live lane's owned paths and
   the last day's landings. Tier is `models.next_work_advisor` per
   `skills/sdlc/templates/models.md`; print `model: <tier> (cap: <cap|none>)` and pass it.
3. Write its picks to `.claude/parallel/next-up.md` and send the operator one plain-text message:
   the picks numbered, one line each, ending `reply "go 1,2,4"`.
4. On the reply, brief each chosen row from `references/brief-template.md` and add it QUEUED.
   Without a reply, queue nothing, unless a standing grant covers queuing advisor picks.

## 6. Keep this session small

- Read, decide and delegate. Hands-on work (a migration, a commit-gate retry, a crawl, a re-land)
  goes to a subagent or a lane: every command's output stays in this context for the rest of the
  session, and one overseer ran 196 commands in 31 hours.
- At each inbox read, check the context size against your window, not a fixed number. Before the
  auto-compact point, at a limit the operator set, or right after an unplanned compaction, write a
  hand-off with `/session-handoff --overseer` and continue in a fresh session: a hand-off keeps what a
  compaction summary drops. The inbox cursor and queue.md carry the state across.
- Taking over: when a hand-off is pending (the SessionStart hook says so), read the note, then the
  inbox from the cursor, then `bash scripts/handoff-state.sh overseer-claim`, which logs the
  take-over in the inbox and clears the marker (an exit 1 "no pending overseer hand-off" means it
  was already claimed: carry on). A session not named `pipeline.loop.overseer` gets
  `/rename <name>` first, or messages addressed to it miss it.

## 7. The tick driver

The repo's cron script, not the model, should:

- skip the model when nothing changed: hash queue.md, `runner.sh status`, `git rev-parse HEAD` and
  the inbox length; if the hash equals the last tick's, log `idle: unchanged` and exit. About a
  quarter of measured ticks were idle and each still loaded a full session;
- start a tick when a runner, a fix round or a landing exits, under the same lock, and keep cron
  as the hourly fallback. With hourly ticks only, a 10-minute lane took 3 hours.
