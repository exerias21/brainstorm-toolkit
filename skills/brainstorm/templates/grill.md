# Grill mode (`--grill`)

Adapted from mattpocock/skills `grilling` (MIT).

Step 1 already states the mechanism: dependency-ordered rounds, facts looked up (as Step 1
says) while decisions stay the user's, a recommendation on every question, no round cap.
Apply it as written. This file is only what `--grill` changes.

- **The skip gate is off.** Interview even a concrete seed. Do not say "skipping" and move on;
  a seed that looks concrete still has branches nobody has decided.
- **Walk the design tree.** Every open decision is a node; a node is askable only once the nodes
  it depends on are settled. The askable set is the frontier. Each round asks the whole frontier
  at once, numbered `Q1`, `Q2`, ... in Step 1's round format, then the answers expose the next
  frontier. A lookup hides only the questions downstream of it.
- **Step 5 is grilled too.** After the user leans toward an approach, keep interviewing on that
  approach (failure modes, what it replaces, what it leaves out) until its decisions are closed.
  Do not treat "I like B" as a settled design.
- **Grill the proof.** When acceptance is a match against an existing system, ask: could this
  check pass while the thing it checks is wrong? Is any input to the comparison derived from the
  old system's own answer? A whole-run total can match while every row under it is wrong.
- **End when no plan-shaping decision is open.** An unknown you could resolve by deciding as a
  careful colleague would goes in Open Questions; it does not keep the grilling going.
- **Confirm before Step 6.** Summarise the shared understanding in a short list of decisions and
  ask the user to confirm or correct it. Write no plan file, and append no `TASKS.md` row, until
  they confirm. A correction reopens the affected branch, then summarise again.
