# Flow: how brainstorm-toolkit works

> **✓ Live contract — current and maintained.**

One visual reference for the whole toolkit, across all three agents (Claude Code, GitHub Copilot,
OpenAI Codex). The toolkit assumes you **start in a repo that already has code and tests** — it is
not a project scaffolder. Per-tool prose guides used to live in `FLOW-CLAUDE-CODE.md` /
`FLOW-COPILOT.md` / `FLOW-CODEX.md`; this file replaces all three.

## Install

```bash
# Plugin marketplace (Claude Code, once public):  /plugin marketplace add <repo> ; /plugin install brainstorm-toolkit
# File install (works today) — pick your agent(s):
bash setup.sh --target . --tools claude          # or: copilot | codex | both | all
```

`setup.sh` writes skills to `.claude/skills/` (Claude), `.github/skills/` (Copilot), and/or
`.agents/skills/` (Codex), plus `AGENTS.md` + `CLAUDE.md` (**copied**, not symlinked), `TASKS.md`,
and `.claude/project.json.example`. Every `project.json` key is optional — skills skip cleanly when
one is missing.

## The flow

```mermaid
flowchart TD
    R["Repo with code + tests"] --> ONB["/repo-onboarding  (run once)"]
    ONB --> CFG["AGENTS.md · .claude/project.json · GOTCHAS.md · TASKS.md"]
    CFG --> PICK{"Size of the ask?"}

    PICK -->|"one bounded fix"| TASK["/task — TDD red→green on current branch; commits only if you ask"]
    PICK -->|"needs ideation"| BS["/brainstorm · /brainstorm-team"]
    PICK -->|"already have a plan"| PLAN["plans/brainstorm-*.md"]
    BS --> PLAN

    PLAN --> SDLC["/sdlc — full pipeline"]
    SDLC --> PIPE

    subgraph PIPE ["Pipeline — one 3-iteration fix budget in Stage 5"]
      direction TB
      S0["0 · Resolve input + scope gate (plan-file runs) — never blocks"] --> S15["1.5 · Sanity check (paths haiku, completeness/gotchas sonnet; parallel)"]
      S15 --> S2["2 · Implement (Sonnet-first; auto single-agent OR decompose→lanes→converge)"]
      S2 --> S3["3 · Generate evals"] --> S5["5 · Validate (test-runner: logs · unit · e2e + plan requirements/flow agent; shared fix loop)"]
      S5 --> S57["5.7 Review + 5.8 Fix (independent reviewer, opt-in)"]
      S57 -.->|"opt-in"| S59["5.9 · Cleanup pass (over-engineering + docstring-currency, opt-in)"]
    end

    PIPE --> HO["Stage 6 hand-off: validated working tree — you commit (no git writes unless --commit)"]
    TASK --> DONE["row closed in TASKS.md"]
```

Skill-repo mode (editing a plugin repo like this one) is **auto-detected** from
`.claude-plugin/marketplace.json` at the repo root: eval-driven stages self-substitute for
structural checks. No flag.

## Pick your entry skill

| Skill | Input | Terminal action | Use when |
|---|---|---|---|
| `/task <desc>` | ad-hoc ask | TDD red→green, working tree left for you; **commits only when you ask** | a one-line fix, a small util, a rename — no evals or flow trace |
| `/sdlc <plan \| task-id \| range \| desc>` | plan, task(s), or ask | full pipeline → **validated tree you commit** | full discipline on work you'll review + commit yourself (e.g. onto an open PR branch); `/sdlc 1-5` runs a queue |

`/sdlc` is the only pipeline skill — it runs every stage and then **stops at the edge of git**,
handing you a validated working tree. It commits only under `--commit` (one local commit), and never branches, pushes, or opens a PR. Ideate
first with `/brainstorm` (which asks clarifying questions when the seed is ambiguous) or
`/brainstorm-team` (multi-agent product research).

## Same pipeline, three runtimes

| | **Claude Code** | **GitHub Copilot** | **OpenAI Codex** |
|---|---|---|---|
| Skills install to | `.claude/skills/` | `.github/skills/` | `.agents/skills/` |
| Pipeline execution | prose, with parallel sub-agent fan-out | sequential prose overlay | sequential prose overlay |
| Parallel sub-agents | yes (Agent tool) | no — inline, sequential | no — inline, sequential |
| Plan mode | yes (`/brainstorm`) | no (linear overlay) | its own plan mode |
| `models.cap` ceiling | resolved and printed per dispatch | advisory — set session model | advisory — set session model |

**Source of truth = the canonical prose.** Each pipeline stage's body lives once in
`skills/sdlc/templates/`; `skills/sdlc/SKILL.md` and the `copilot/` and `codex/` overlays all
point at the same template. Nothing in this repo runs a Workflow any more. Change the template
first, then the overlays — see [`../AGENTS.md`](../AGENTS.md).

## Model tiers

- **Fan-out is Sonnet-first.** Every tier is a `models.<role>` key in `project.json` (no CLI flag); `models.cap`
  is an optional **ceiling** — it only lowers dispatches above it (Opus→cap), never raises Haiku/Sonnet.
  Setting a role key to `"opus"` is the opt-up. Canonical spec: `skills/sdlc/templates/models.md`.
- **Reviewer axis (shipped, opt-in).** The Review→Fix stage adds a *separate* reviewer model
  (default **Opus** — strong, independent from the Sonnet implementer), opt-in via
  `pipeline.review_fix.enabled: true`. Fable is a cost-aware opt-in (`models.code_review: "fable"`) — now usage-billed
  after its 2026-07-07 promotional sunset. Design of record:
  [`REVIEW-FIX-STAGE.md`](REVIEW-FIX-STAGE.md). Live contract:
  [`../skills/sdlc/templates/stage-5.7-review-fix.md`](../skills/sdlc/templates/stage-5.7-review-fix.md);
  design history: [`REVIEW-FIX-STAGE.md`](REVIEW-FIX-STAGE.md).

## Utilities (any time)

`/sdlc-status` (work queue) · `/gotcha` (log a project pitfall) · `/repo-health` (read-only hygiene sweep). Opt-in extras
(`setup.sh --extras`): `/test-check` (run configured tests + log audit) · `/plan-html` (render a plan as
shareable HTML) · `/dead-code-review`. The plan⇄code flow trace runs inside Stage 5.

## Deeper references

- [`CONVENTIONS.md`](CONVENTIONS.md) — canonical naming: stage names, slugs, artifact IDs, flags (the contract every skill reads).
- [`REVIEW-FIX-STAGE.md`](REVIEW-FIX-STAGE.md) — historical design record for the adversarial Review→Fix stage and the reviewer-model axis. The stage shipped; its live contract is `skills/sdlc/templates/stage-5.7-review-fix.md`.
- [`PHASE-1-STATE-ENVELOPE.md`](PHASE-1-STATE-ENVELOPE.md) — the `.claude/pipeline/<slug>/` state envelope design + deferred backlog.
- [`../AGENTS.md`](../AGENTS.md) — skill-authoring rules for contributors · [`../README.md`](../README.md) — install + full skills table.
