# Naming Conventions

**Status**: live contract — canonical. New skills, artifacts, and flags follow these rules. See "Migration Policy" for how existing inconsistencies are handled.

**Drafted**: 2026-04-25, dogfooded `/brainstorm` (4 lens agents in parallel — first principles, inversion, cross-domain k8s, constraint removal). See "Provenance" at the bottom.

**What is live here**: the naming rules — skill names, stage names, artifact IDs, and the
**slug derivation algorithm**, which `/sdlc` Stage 0 and `state-schema.md` both cite and depend
on. Those are load-bearing today.

**What is not**: this document was drafted alongside a multi-phase roadmap, and still names
skills and flags from it — `/pbi`, `/brd-ingest`, `/approve`, `/deploy`, `--inspect` and the
`pbis/` and `delivery/` artifact trees. **None of those exist.** They are kept as the naming
record for anything built later, not as a description of the toolkit. The shipped skill set is
the table in `README.md`.

---

## Goals

1. **Prevent real bugs.** Conventions exist to defend against silent failures (case-sensitive path lookups breaking on Linux CI, decimal stage numbers sorting incorrectly, ID prefix collisions, JSON key drift between skills). Aesthetic consistency is a side-effect, not the goal.
2. **Stay enforceable.** Anything in this doc must be lintable by `validate_skills.py`. Conventions that can't be checked rot.
3. **Be incremental.** New artifacts follow the standard from day one. Existing artifacts migrate when their skill is touched anyway. We don't churn for cosmetics.

---

## The two-axis split (identity vs metadata)

Lifted from Kubernetes RFC 1123 + label/annotation discipline. The k8s lesson:

- **Identity** = anything machine-parsed: looked up by path, used as a primary key, embedded in URLs, regex-matched. Strict rules. No room for variation.
- **Metadata** = anything queryable but not identity: descriptive frontmatter, JSON config keys, freeform annotations. Looser rules; namespaced extensions allowed.

**Identity** in brainstorm-toolkit: skill names, stage names, artifact IDs, file/directory paths, command-line flags.

**Metadata** in brainstorm-toolkit: SKILL.md frontmatter values, `project.json` keys, in-prose descriptions, template substitution variables.

Apply different strictness to each.

---

## Identity rules (strict)

All identity-form names match this regex:

```
^[a-z0-9]([a-z0-9-]*[a-z0-9])?$
```

Translation: lowercase letters and digits only, hyphens allowed only in the middle (not as first or last char), single-character names allowed.

This is RFC 1123 — the same rule Kubernetes enforces on every Pod, Service, and CRD. Filesystem-safe across Linux/macOS/Windows. Greppable. Sortable.

### Skill names

Form: lowercase-kebab matching the skill's directory and frontmatter `name`.

```
skills/<name>/SKILL.md          # name in frontmatter == directory name == slash-command
extras/skills/<name>/SKILL.md   # the same rule for an opt-in extras skill
```

Examples (all current skills already comply):
- `brainstorm`, `sdlc`, `task`, `gotcha` — single-token
- `repo-onboarding`, `test-check`, `dead-code-review`, `brainstorm-team`, `repo-health`, `code-tour`, `plan-html`, `sdlc-status` — multi-token kebab

Never-built roadmap names, kept for reference only: `pbi`, `brd-ingest`, `pbi-decompose`, `approve`, `deploy`, `monitor`, `rollback`, `coverage`. All would comply.

### Stage names

Form: lowercase-kebab semantic verb or verb-phrase. **Never decimal-versioned.**

Use these names in `run.json.stage` and `stage-outputs/<name>.json`:

```
parse              # Stage 1
sanity-check       # Stage 1.5
decompose          # Stage 2a (only when the gate fans out)
implement          # Stage 2 (single-agent path)
implement-<lane>   # Stage 2b sidecar, one per lane (decomposed path)
converge           # Stage 2c (only when decomposed)
generate-evals     # Stage 3
validate           # Stage 5 (test suite)
plan-validate      # Stage 5.5 (api/ui/data validators)
flowsim            # Stage 5.6 (retired: the skill is deleted; the flow trace is Stage 5 axis (b), recorded in validate.json data.flow[])
review             # Stage 5.7 (adversarial N-lens review; skipped when the reviewer-model axis resolves off)
review-fix         # Stage 5.8 (fix loop over confirmed findings; single cumulative sidecar, see state-schema.md)
cleanup            # Stage 5.9 (opt-in quality-only lens pass; see stage-5.9-cleanup.md)
secret-scan        # Stage 6 step 2
pr-create          # Stage 6 step 3
report             # Stage 7
```

Human-facing prose in `SKILL.md` may continue using "Stage 1.5" labels for cognitive clarity, but the **machine-readable name** in JSON sidecars and run state is always the semantic kebab form.

**Why not zero-padded integers** (`01-parse`, `02-sanity-check`)? Because future stage insertions force renumbering of every stage after the insertion point — same fragility as decimals, just shifted. Semantic names are stable.

**Ordering** of stages lives in an explicit array in `run.json` or the SKILL.md, not in the names.

### Artifact IDs

Form: lowercase 2-to-4-letter prefix + hyphen + zero-padded 3-digit sequence (overflows naturally to 4+ digits).

| Type | Prefix | Examples |
|---|---|---|
| Task | `task` | `task-001`, `task-042`, `task-1337` |
| PBI | `pbi` | `pbi-001`, `pbi-007` |
| BRD | `brd` | `brd-001` |
| Requirement | `req` | `req-001`, `req-014` |
| SonarQube issue | `sonar` | `sonar-122` (3-letter prefix to prevent future collision) |

Rules:
- **Prefix is at least 2 characters.** Single-letter prefixes (`t-1`) collide with future ID types.
- **Zero-padded to at least 3 digits.** Stable alphabetic sort: `pbi-001`, `pbi-009`, `pbi-010` sort correctly; `pbi-1`, `pbi-9`, `pbi-10` do not.
- **Lowercase prefix.** Mixed-case (`PBI-007` vs `pbi-007`) creates two IDs for the same thing.
- **Padding overflow is fine.** `pbi-1000` is still sortable against `pbi-001` because Python/grep/git all sort by codepoint.

### File and directory paths

Form: lowercase-kebab segments, each segment matching the RFC 1123 regex.

| Path | Role | Tracked? |
|---|---|---|
| `requirements/brd-001.md` | Human-authored input specs (BRDs) | Yes |
| `pbis/pbi-001.md` | PBI artifacts (frontmatter + acceptance criteria — the "what") | Yes |
| `plans/brainstorm-<slug>.md` | Implementation plans (the "how" — from `/brainstorm`, `/pbi`, `/pbi-decompose`) | Per-repo (gitignored on plugin repo, often tracked on consumers) |
| `plans/tasks/task-001.md` | Task plan stubs | Same as `plans/` |
| `docs/plans/<slug>.md` | The same implementation plans, but in a **skill repo** (`.claude-plugin/marketplace.json` at repo root, auto-detected the same way `/sdlc` detects one) — `/brainstorm` drops the `brainstorm-` prefix there since it's alongside this repo's own hand-authored plans; `/brainstorm-team` keeps its `team-brainstorm-` prefix to avoid colliding on the same topic-slug | Yes (this repo tracks its own `docs/plans/`) |
| `delivery/pbi-001.json` | Machine-generated, persistent artifacts (delivery manifests, BRD-coverage reports, post-deploy verification matrices) | Yes |
| `delivery/post-deploy-<env>-<timestamp>.json` | Post-deploy verification results | Yes |
| `.claude/pipeline/<slug>/` | Machine-generated, ephemeral state (per-run state envelope) | No (always gitignored) |

Persistence rule: stakeholders read `delivery/`; only `--resume` and post-mortem tooling reads `.claude/pipeline/`.

**Filenames inside identity paths are also lowercase-kebab.** No `Plans/`, no `pbi_001.md`, no `BRD-001.md`.

**One canonical role per directory — exclusivity is enforced.** A given artifact type lives in exactly one directory; cross-storage is forbidden. Concretely:
- BRDs live in `requirements/` and *only* `requirements/`. A BRD in `plans/` is a bug.
- PBIs live in `pbis/` and only `pbis/`. A PBI front-matter file in `plans/tasks/` is a bug.
- Post-deploy results live in `delivery/` and only `delivery/`. A `plans/post-deploy-*.json` is a bug.
- Run state lives in `.claude/pipeline/` and only `.claude/pipeline/`. A run.json in `delivery/` is a bug.

Rationale: state-envelope code stores paths and looks them up. Two homes for one concept = one of them is silently stale, and `--resume` picks the wrong one.

### Slug derivation

Every identity-form slug used by `/sdlc`, `/pbi`, branch naming, and pipeline state is derived deterministically from the source plan file. Same input → same slug, every time, on every OS.

Algorithm:
1. Start with the plan filename minus its extension (e.g., `plans/brainstorm-add-orders.md` → `brainstorm-add-orders`).
2. Strip the leading well-known prefix if present (`brainstorm-`, `team-brainstorm-`, `pbi-NNN-`, `task-NNN-`) → `add-orders`.
3. Lowercase. Replace any character not in `[a-z0-9-]` with `-`. Collapse runs of `-`. Trim leading/trailing `-`.
4. Result must match the identity regex `^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`. If it doesn't (e.g., the plan filename was empty or all-symbols), the slug derivation FAILS and the calling skill stops with a clear error.

This is mechanical, predictable, and case-insensitive — the latter critical because case-mismatched slugs ("AddOrders" vs "addorders") are the exact bug the lowercase-FS rule defends against.

**Queued per-item slugs (`/sdlc --queue`).** A queue loops many `TASKS.md` rows that all reference *one* plan file — so the plan-file slug above is **shared** across them and can't identify a per-item envelope. A queued item therefore derives a **distinct** slug: `<plan-slug>-<row-id>` (the row's stable id, lowercased — e.g. plan `verify-queue` + row `Q1` → `verify-queue-q1`), or, when the row links a `plans/tasks/task-N-<slug>.md`, that task slug. Same row → same slug → resumable; different rows → different `.claude/pipeline/<slug>/` dirs → no collision.

### Command-line flags

Form: lowercase-kebab. Specific patterns:

- **Boolean negation**: `--no-X` (e.g., `--no-cache`, `--no-verify`). Older `--skip-X` aliases in third-party tools continue to work; `--no-X` is the canonical form going forward.
- **Boolean positive**: bare `--X` (e.g., `--force`).
- **Numeric limits**: `--max-X` or `--min-X` (e.g., `--max-retries`, `--max-hops`).
- **Modes / enums**: `--X <value>` (e.g., `--vet light`, `--profile core`, `--tools both`).
- **Targeted runs**: `--X <id>` (e.g., `--pbi pbi-007`, `--sonar sonar-122`, `--inspect <slug>`).

---

## Metadata rules (looser, namespaced)

### Skill frontmatter

YAML frontmatter at the top of every `SKILL.md`. Keys follow these rules:

- **Top-level keys**: `name`, `description`, `argument-hint`, `metadata`, `disable-model-invocation` (Copilot-specific). These are Claude Code / Copilot ecosystem keys; don't rename.
- **Toolkit-scoped extensions** live under `metadata` with prefix `brainstorm-toolkit-`. Pattern: `metadata.brainstorm-toolkit-<scope>: <value>`.
  - `metadata.brainstorm-toolkit-applies-to: claude | copilot | claude copilot`
  - `metadata.brainstorm-toolkit-profile: core | pipeline | both`
  - Future toolkit-scoped keys follow this pattern.
- **Values for enum keys are lowercase-kebab** matching the identity rule (because they're effectively identifiers — looked up in `setup.sh` filtering logic).

### `project.json` keys

Form: snake_case (lowercase, underscore separator).

This intentionally diverges from CLI flag kebab-case because:
- `project.json` is JSON, not CLI. JSON ecosystem (linters, schemas, JS access via `cfg.eval_runner`) prefers underscores.
- All existing keys are already snake_case (`e2e_max_fix_loops`, `gotchas_file`, `main_branch`). Migrating would break consumers for no benefit.

Convention:
- Top-level keys: `test`, `logs`, `eval`, `gotchas_file`, `main_branch`, `modules`, `pipeline`.
- Nested keys: also snake_case (`eval.thresholds.min_pass_rate`, `pipeline.skip_secret_scan`).
- **Leading underscore for "metadata-not-config"**: `_comment`, `_runner_options`, `_thresholds_comment` are documentation strings the runner ignores. Pattern in use; codify it.

### Stage-output JSON keys

Form: snake_case (matches `project.json` ecosystem).

```json
{
  "status": "pass",
  "summary": "3 agents OK",
  "started_at": "2026-04-25T10:00:00Z",
  "ended_at": "2026-04-25T10:00:28Z",
  "data": {
    "agent_results": [...]
  }
}
```

### Template substitution variables

Form: `{snake_case}` curly-brace placeholders.

Why this differs from identity rules: template variables are NOT identifiers in the system. They're substitution syntax in a templating language, like Helm's `.Values.fooBar` or Jinja's `{{ var }}`. Different layer, different rule.

```
{feature_name}, {plan_file}, {feature_slug}, {results_json}, {file_paths}
```

---

## Filename conventions (ecosystem-respecting exceptions)

Some filenames must follow external ecosystem conventions, not RFC 1123. These exceptions are explicit and finite:

| File | Form | Why exception |
|---|---|---|
| `SKILL.md` | UPPERCASE | Claude Code skill spec; required form |
| `AGENTS.md`, `CLAUDE.md`, `TASKS.md`, `GOTCHAS.md`, `README.md`, `LICENSE` | UPPERCASE | Markdown ecosystem convention for top-level project docs; recognized by GitHub UI, agent SDKs, IDEs |
| Design docs in `docs/` (e.g., `CONVENTIONS.md`, `FLOW.md`, `REVIEW-FIX-STAGE.md`, `PHASE-1-STATE-ENVELOPE.md`) | UPPERCASE-KEBAB | Project convention for design docs; visually distinguishes from runtime artifacts |
| Skill bundled resources (e.g., `skills/sdlc/templates/stage-2-implement.md`) | lowercase-kebab | Identity (Loaded by skill at runtime via path lookup) |

The rule: **identity paths are RFC 1123; doc filenames follow ecosystem.** When in doubt, ask: "is this file looked up by a tool, or read by a human?" Tool lookup → identity rules. Human reading → ecosystem.

### Where a doc lives — `docs/` vs `skills/<name>/references/`

The naming rule above has a placement sibling. **`docs/`** holds maintainer/architecture docs and
see-also targets — plugin-repo only, **never installed by `setup.sh`** (zero consumer token weight).
**`skills/<name>/references/`** holds material a skill's prompt instructs the agent to open and
**load** at runtime — `setup.sh` copies the whole skill tree, so it ships into every consumer of that
skill. Placement test: does the skill **LOAD** the file to do its job (→ `references/`), or merely
**CITE** it (→ `docs/`)? A citation is a pointer, not a payload — moving a cited/see-also doc into
`references/` ships maintainer prose (installed once per tool — up to three identical copies under
`--tools all`) to consumers who never open it. Per-tool overlays replace the canonical skill tree
wholesale, so a *tool-specific* runtime reference must live in that overlay's own `references/`.

---

## Migration policy

**Skill names**: NO aliases — one name per skill, no back-compat shims. All current names comply with RFC 1123 (the audit found zero non-compliant skills). The earlier flagged `/gotcha vs GOTCHAS.md` was a false alarm — the skill operates on the file; they correctly follow different conventions.

**Model flags removed**: `--model` / `--review-model` removed; every tier is a project.json key (`models.<role>`, `models.code_review`; review is switched on by `pipeline.review_fix.enabled`). No aliases, no shim — a leftover flag is ignored. Contract: `skills/sdlc/templates/models.md`; the old-to-new key map is in `docs/MODEL-AXES.md`. (`scripts/loop-runner.sh --model M` is an unrelated engine-CLI flag and is untouched.)

**Skill deletion**: `/flowsim` deleted; its trace is Stage 5 axis (b) of `plan-conformance-validator`, so the idea runs on every `/sdlc` validate and no standalone entry point remains. Prose that called that axis "flowsim" now says "flow trace"; the retired stage name above is kept only so old run envelopes still read.

**Skill moves**: `brainstorm-team`, `code-tour`, `docstring-sync`, `test-check`, `dead-code-review` and `plan-html` moved from `skills/` to `extras/skills/` (the `brainstorm-toolkit-extras` plugin, `setup.sh --extras`). Names are unchanged, so no alias is needed; a default install no longer carries them.

Renames are **rare but not forbidden** — `/sdlc-lite` → `/sdlc` (after the two pipeline skills merged) and `/status` → `/sdlc-status` (a collision with a pre-existing user skill) both happened. When one is unavoidable:

> **Never run `s|/old|/new|g` across the repo.** A global substitution rewrites every sentence that *talks about* the name, not just the name, and the damage is silent — `validate_skills.py` and `check_install_refs.py` only prove that **paths resolve**, so none of it fails CI. Six corruptions have shipped this way: a `FLOW.md` diagram showing `/sdlc` doing "branch → commit → push → PR" (it does no git writes), `` `sdlc`, `sdlc`, or `task` ``, and three distinct table rows collapsing under one command.

Instead: grep first, read every hit, edit by hand. **Attribution sentences keep the OLD name** ("absorbed from the former `/next`", "replaces `/codelearn`") — naming the old skill is the entire point of the sentence, and a blind replace turns it into a claim that the thing replaced itself.

Then run two checks, because they catch different failures:

1. **Collapsed pairs** — the same command named twice in one sentence. Needs `-P`
   (backreference); `-E` is not enough, and ugrep rejects it outright:
   ```bash
   grep -rnP '`(/[a-z][a-z-]*)`[^`]{0,40}`\1`' --include='*.md' . \
     | grep -v 'docs/archive/\|docs/gap-analysis/'
   ```
   It over-reports (a command legitimately repeated in one sentence is common), so read every hit — the list is short.
2. **The fact the rename invalidated** — a token check cannot see this one. After the pipeline merge the load-bearing claim was "`/sdlc` does no git writes", so `grep -rn "opens a PR\|touches git history"` was the query that surfaced the wrong-fact prose.

Exclude `docs/archive/` and `docs/gap-analysis/` from both: those are deliberate historical records, and a rename must **not** rewrite them.

Both manual greps above, plus the config-key and citation checks that catch the class of bug
a rename or a design decision otherwise leaves behind, are now automated by
`scripts/ci/check_contracts.py` (runs in the `setup-roundtrip` workflow). Running it by hand
after a rename is a useful sanity check, but it is not a substitute for reading every hit —
a command legitimately repeated in one sentence still needs a human judgment call, which the
script surfaces as an allowlist entry with a reason, not a silent skip.

**Artifact IDs**: aliases supported indefinitely. `task-N` (legacy, no padding) is recognized as equivalent to `task-NNN` by any code that resolves task IDs. New artifacts use the canonical zero-padded form. No batch migration.

**Flags**: aliases supported indefinitely in skills that still take flags. `/task` is zero-flag by design. `/sdlc` ships `--no-review` (see `models.md`), which follows the `--no-X` form above; the former `--model <tier>` and `--review-model <name>` flags are gone (see below). Skills that do accept flags use `--no-X` for boolean negation; older `--skip-X` aliases are tolerated where they appear historically.

**Paths**: forward-only. New artifacts land in canonical directories. Existing artifacts in old layouts stay where they are — moving them would break references in tracked plan files.

**Frontmatter**: forward-only. `metadata.brainstorm-toolkit-applies-to` (current) is canonical. Legacy top-level `applies-to` continues to work in `setup.sh` (already documented in code) but is deprecated.

**Stages**: opt-in. Existing skills using "Stage 1.5" prose remain. New skills, plus the run.json schema in Phase 1, use semantic names. Conversions of existing skills happen when those skills are edited for other reasons.

**Line ceilings**: `AGENTS.md` rule 3 formerly ran a two-tier house rule (≤100 lines
for a utility skill, ≤300 for an orchestration skill) with a three-row named-exceptions table
for the skills that ran over it. `sdlc` (327 lines at last measurement) and `brainstorm` (332
lines) were two of those three rows: `sdlc`'s length is the orchestration surface itself —
every stage body already lives in `templates/`, so what remains in the skill is gate + contract
for 15 stages' worth of them. `brainstorm` grew deliberately twice — once when the
question-asking ceiling was removed (an interview that stops early is the more expensive
failure there), and again when Step 1 gained dependency-ordered rounds plus the
facts-vs-decisions rule ported from `mattpocock/skills`' `grill-me`. (The third row, `code-tour`,
was not a length exception at all — its prose *is* the product, and that rationale is now the
rule's general principle rather than a table entry.) The two-tier rule and the table are retired
in favor of a flat 500-line cap (the Agent Skills spec ceiling); at 327/332 lines neither skill
is anywhere near it, so this paragraph is a record of why they used to be exceptions, not a
description of a current one. Line counts drift — treat the numbers above as of this change.

The principle: **conventions defend against future bugs; they don't justify retroactive churn.**

---

## Enforcement (`validate_skills.py` lints)

The standard is enforceable, not just documented. `validate_skills.py` grows these checks as Phase 1 1B/1C/1E land:

| Lint | Severity | What it catches |
|---|---|---|
| Skill name matches `^[a-z0-9]([a-z0-9-]*[a-z0-9])?$` | error | Filesystem-portability bug across Linux/macOS/Windows |
| Skill `name` in frontmatter == directory basename | error | Setup.sh routing miss |
| `metadata.brainstorm-toolkit-applies-to` present and ∈ {`claude`, `copilot`, `claude copilot`} | error | Tool routing bug |
| `metadata.brainstorm-toolkit-profile` present and ∈ {`core`, `pipeline`, `both`} | error (after Phase 1 1E lands) | Profile filter bug |
| Bundled resource references in SKILL.md prose resolve to real files | error | Broken `templates/` references |
| Marketplace.json registers every skill in `skills/*/` | error | Unregistered skill won't ship |
| `project.json` keys are snake_case | warning | Drift watch |
| Flag examples in argument-hint follow `--no-X` for negation | warning | Drift watch |
| Consumer `.gitignore` contains `.claude/pipeline/` after `setup.sh` runs | error (after Phase 1 1A lands) | Run-state leakage into version control |
| Slug derivation matches the algorithm in this doc (single Python helper, used by every consumer) | error | Cross-OS case-mismatch bugs |
| Identity paths contain no uppercase characters | error | Linux/macOS portability |
| Stage names in `run.json` and `stage-outputs/*.json` filenames match `^[a-z0-9]([a-z0-9-]*[a-z0-9])?$` | error (after Phase 1 1A lands) | Sort-order and lookup bugs |

Errors block CI; warnings show up in the report and accumulate. After Phase 1 ships, warnings can graduate to errors with a deprecation window.

---

## The four MVP rules (load-bearing for Phase 1)

If only four conventions ever stick, these are the four. They're load-bearing because Phase 1's state envelope reads or writes them:

1. **Skill names match RFC 1123 + are identical to their directory + match `name` in frontmatter.** State envelope keys runs by skill name.
2. **Stage names are semantic lowercase-kebab, never decimal-versioned.** Used as `run.json.stage` and `stage-outputs/<name>.json` filenames; sort and lookup must be stable.
3. **Artifact IDs are lowercase 2-to-4-letter prefix + zero-padded sequence.** `--resume` and `--inspect` look up runs and PBIs by ID; mixed-case or unpadded IDs cause silent mis-matches.
4. **One canonical role per directory** (`requirements/`, `pbis/`, `plans/`, `delivery/`, `.claude/pipeline/`). State envelope stores paths; two homes for one concept = silent corruption.

The other rules in this doc (frontmatter, JSON keys, template vars, flag negation) are quality-of-life. The four above are correctness.

---

## Decided (settled by this doc)

These were "open" in earlier drafts; the brainstorm + validator pass closed them. Recorded here so future readers don't reopen them as bikeshedding.

- **Empty-state for ID counters** — fresh repos start at `<prefix>-001` (e.g., `task-001`, `pbi-001`). Repos with legacy `task-N` rows continue working; new artifacts use the canonical zero-padded form.
- **Multi-word identifiers in the same prefix family** — no sub-IDs (`pbi-007a` / `pbi-007-1` are forbidden). PBIs don't subdivide. If you need more granularity, decompose into multiple PBIs (`pbi-008`, `pbi-009`).
- **Phase-2 / Phase-6 skill names** (`/brd-ingest`, `/pbi-decompose`, `/approve`, `/deploy`, `/monitor`, `/rollback`, `/coverage`) — locked as canonical. All comply with the identity rule. No bikeshedding when these are built.
- **Stage naming in `run.json`** — semantic kebab (`parse`, `sanity-check`, `implement`...), never decimals. Settled in this doc, supersedes any earlier "open question" framing in `PHASE-1-STATE-ENVELOPE.md`.

## Agent dispatch (install-root resolution)

**Rule: dispatch helper agents by TYPE, never by hardcoded `.claude/agents/<name>.md` path.**

The toolkit installs two ways, and they expose agents differently:

| Install mode | Agent tree on disk | Dispatchable type |
|---|---|---|
| **Plugin** (`/plugin`, `claude plugin install`) | `<CLAUDE_PLUGIN_ROOT>/agents/` — **no `.claude/agents/` exists** | `brainstorm-toolkit:<name>` |
| **Vendored** (`setup.sh`) | `.claude/agents/` | bare `<name>` |

A hardcoded `.claude/agents/<name>.md` read-instruction therefore **dangles on every
plugin-only install** — the sub-agent gets a missing file and improvises. This was a live
bug in `/e2e-loop` and `/sdlc` Stage 5.5 until 2026-08-04.

Correct form, in priority order:

1. `subagent_type: "brainstorm-toolkit:<name>"` (plugin install), or bare `<name>` (vendored).
   The definition arrives as the agent's system prompt — no file read needed.
2. Only if neither type resolves (Copilot/Codex, which have no typed dispatch): read the
   definition from `${CLAUDE_PLUGIN_ROOT}/agents/<name>.md` **or** `.claude/agents/<name>.md`,
   naming both so the agent can resolve whichever is present.

**Typed dispatch requires YAML frontmatter** (`name:` + `description:`) on every file in
`agents/` — that is what registers the agent under *both* modes and what gives it a real
description instead of a placeholder. A frontmatter-less agent file is not reliably
dispatchable.

The same two-root rule applies to **skill-tree paths** (`templates/*.md`):
`<CLAUDE_PLUGIN_ROOT>/skills/…` under a plugin install, `.claude/skills/…` when vendored.
Prose skills name both inline; `setup.sh` rewrites the citation prefix at install time
(`install_shared_templates()`), and `scripts/ci/check_install_refs.py` fails CI if a cited
template does not resolve in a fresh install. Exception: `.claude/skills/**` appearing as a
**glob pattern** for skill-repo detection is a path *match*, not a path *resolution* — leave
those alone.

## Open questions

These remain genuinely unresolved but are non-blocking:

Argument-hint enumerations use the pipe form without angle brackets: `[--vet light|deep|ultra|none]`.

1. **Slug-collision policy**: if two `/sdlc` runs derive the same slug (e.g., a user runs `/sdlc plans/brainstorm-feature.md` twice in different working trees), should the second invocation auto-append a suffix (`feature-2`), error out, or silently overwrite? Recommend: error out unless `--force-slug` is passed. Still unresolved; `/sdlc --resume` currently reuses the envelope, so a second run against the same slug resumes rather than collides.

---

## Provenance

This document is the output of a dogfooded `/brainstorm` session on 2026-04-25, run on the brainstorm-toolkit repo itself. Four lens agents (First Principles, Inversion, Cross-Domain Analogy, Constraint Removal) ran in parallel to stress-test the convention proposals before drafting.

**Key insights that shaped the doc**:

- **First Principles** identified four load-bearing axes (IDs, stages, paths, skill names) and explicitly deferred four cosmetic ones (flag prefixes, casing of unrelated files, template vars, JSON key style). The "MVP rules" section above is this finding distilled.
- **Inversion** ranked conventions by blast radius. The lowercase-FS rule and decimal-stage rule are in the "errors" tier of `validate_skills.py` lints because of this lens — they cause real bugs that hide locally and bite in CI.
- **Cross-Domain Analogy (Kubernetes RFC 1123)** contributed the **identity vs metadata split**. Without it, this doc would over-constrain frontmatter (which benefits from namespaced extensibility) or under-constrain skill names (which must be filesystem-safe across all major OSes).
- **Constraint Removal** revealed that the standard is **mostly descriptive, not prescriptive** — most existing skills already comply. The "Migration policy" section is shaped by this finding: don't churn what already works; just write down the rule that codifies it. Specifically caught my false-positive recommendation to rename `/gotcha → /gotchas` (the skill doesn't need renaming; it already complies).

**Productive disagreement**: Cross-Domain proposed migrating frontmatter from `brainstorm-toolkit-applies-to` to k8s-style `brainstorm-toolkit/applies-to`. Constraint Removal correctly noted this would force a migration with no functional benefit (YAML parses both, downstream tooling already works). Resolution: adopt the *philosophy* of identity-vs-metadata (the load-bearing insight) without changing the wire format (cosmetic).

**One false-positive corrected**: my pre-brainstorm audit flagged `/gotcha vs /gotchas` as an inconsistency. The skill is the *action* (identify gotchas); `GOTCHAS.md` is the *collection*. Two different conventions, both correct. No rename needed.

**Phase 1 dependency**: this document is a prerequisite for Phase 1 implementation. Sub-deliverable 1A (state envelope) reads stage names; 1B (`--resume`) keys on artifact IDs; 1D (`/pbi`) writes to `pbis/`; 1E (profile filtering) reads frontmatter `metadata.brainstorm-toolkit-profile`. All four depend on the rules above being settled.
