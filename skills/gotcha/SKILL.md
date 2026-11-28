---
name: gotcha
description: >
  Maintains a running log of project-specific "gotchas" — non-obvious pitfalls, traps, and hard-won
  lessons that have caused bugs or wasted time in this codebase. Use this skill proactively whenever
  writing or modifying code in any area where a prior gotcha has been recorded. Also use when the
  user invokes /gotcha to add a new entry or review existing ones. Consult the project's GOTCHAS.md
  before writing code in any area where a known pitfall exists.
argument-hint: "[category] description of the gotcha"
metadata:
  brainstorm-toolkit-applies-to: claude copilot codex
---

# Gotcha Log

This skill manages a living document of project-specific pitfalls.

## Config

Reads `gotchas_file` from `.claude/project.json` (default: `GOTCHAS.md` at the repo root).

## When invoked with `/gotcha` (no arguments)

Read and display the current gotcha list from the configured file, organized by category.
Summarize the count per category and highlight any gotchas relevant to recent conversation
context.

## When invoked with `/gotcha <text>`

Add a new entry to the gotchas file. Parse the argument to extract:
- **Category**: Match against existing categories, or infer from context. If the text starts
  with a category tag in brackets like `[Database]` or `[Testing]`, use that. Otherwise,
  infer from keywords.
- **Title**: A short, scannable name for the gotcha.
- **Description**: What goes wrong — the surprising or non-obvious behavior.
- **Why**: Why this happens (root cause).
- **Fix**: The correct approach or workaround.

Use this format when appending:

```markdown
### Title Goes Here
**Added**: YYYY-MM-DD
**Why**: Root cause explanation.
**Fix**: The correct approach.
**Paths**: optional, comma-separated globs of the files it applies to (e.g. `src/db/**, migrations/*.sql`)

Description of the gotcha — what goes wrong and how you'd encounter it.
```

Add `**Paths**:` whenever the gotcha belongs to specific files: the `gotcha-inject.sh` hook
matches it against the file being edited. Omit it for a cross-cutting gotcha.

Place the entry under the correct category heading. If the gotchas file doesn't exist,
create it with a default category structure (see below). If a similar gotcha already
exists, update it rather than creating a duplicate.

## When writing code

With `pipeline.gotchas.inject: true` the `gotcha-inject.sh` hook puts the entries covering a file in context when it is edited; otherwise read the gotchas file before touching an area it covers.

## Capture at loop-exit (model-invoked) — the shared protocol

The delivery skills (`/task`, `/sdlc`) run this at the end of a
run. Goal: turn a hard-won trap into a durable entry **without capture fatigue**.

**Objective trigger — auto-draft ONLY on hard evidence of a trap:**
- a test / eval / flow-trace fix-loop actually ran and **failed-then-recovered**, or
- the user explicitly voiced surprise ("huh", "that's a gotcha", "didn't expect"), or
- `/sdlc`'s review stage fixed a finding whose `category` was already fixed in ≥ 2 earlier
  runs (its Stage 6 step 4 defines the check). One draft per run covers all triggers: skip this
  one, or fold it in, when another trigger already drafted.

A clean run (no fix-loop, no surprise) produces **no prompt** — skip silently.
Do not gate on a vibe like "was anything non-obvious?"; that fires every run.

**When triggered:** auto-draft the entry yourself in the format above (don't make
the user compose it), route it through the **dedup check** (update a similar
existing entry, never duplicate), and ask a **single** confirm before writing.
Create `gotchas_file` only on confirm. Emit `/gotcha <drafted text>` — never a
bare `/gotcha` (that's review mode). If the user declines, the caller may drop a
`.next-action` sentinel instead (see each delivery skill's seam step).

## Default Categories

When creating a new gotchas file, start with these category headings (omit any that
don't apply to the project):

- Database/SQL
- Auth/Session
- API/Routing
- Frontend
- Testing
- Integrations (LLM, third-party APIs, webhooks)
- Infra (Docker, deployment, environment)
- Logging/Observability
- Code Hygiene

Projects should add, remove, or rename categories to fit their domain.
