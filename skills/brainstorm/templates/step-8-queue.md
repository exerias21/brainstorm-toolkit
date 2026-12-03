# Step 8 — hand-off in an orchestrated repo (body)

Loaded by `skills/brainstorm/SKILL.md` Step 8 when `pipeline.handoff.route` is `"queue"`, or
`"auto"` and `.claude/parallel/queue.md` exists. An orchestrator runs this repo's rows as lanes
(brief, runner, reviewer, merge queue); `/sdlc` on the whole plan here would collide with them.

Write no `/sdlc` sentinel. Print the `TASKS.md` rows Step 6 added and say the orchestrator's refill step (the
`orchestrate-parallel-agents` skill's tick prompt, Refill) briefs and queues them; offer to write
the first lane's brief now from that skill's brief template (Claude only; on other runtimes
just list the rows). Stop there. (`pipeline.handoff.route: "sdlc"` never loads this file.)
