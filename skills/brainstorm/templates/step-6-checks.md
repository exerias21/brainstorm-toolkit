# Step 6 checks — citations and older rows (body)

Loaded by `skills/brainstorm/SKILL.md` Step 6, after the plan file is written and its rows are
appended, before Step 6.5.

**Cite-check the plan.** Run
`bash scripts/plan-cites.sh check <plan path>` (`--decisions <file>` when the decision log is not
`DECISIONS.md`). It lists cited paths that do not exist, line numbers past the end of a file and
decision-log dates that are not in the log. Fix each one, or confirm a missing path is a file the
plan creates. Then open every `path:line` and decision entry the plan relies on and confirm it
says what the plan claims (a guard that is test-only, a second denier on the same path): the
script proves the citation exists, not that it is right. Errors found here cost one edit; found
at Step 7 they cost a revision round.

**Rows that predate the plan.** Grep the open `TASKS.md` rows, other than the ones just added, for the topic's
keywords and for the files the steps touch. For each hit, ask the user in one round (recommended
answer first) whether to **retag** it (add `_plan: [topic-slug]_` to its trailer, so it closes
with the plan) or **supersede** it (`bash scripts/close-tasks.sh mark --file TASKS.md --row <text>
--state done`, then add `_superseded-by: [topic-slug] step N_` to its trailer), or leave it. A
step of an older plan that this plan replaces is superseded the same way. List the retagged and
superseded rows in the plan's Open Questions, so nothing silently changes hands.
