# Loop context hygiene — keeping long `--queue`/auto-continue runs cheap

> **✓ Live contract — current and maintained.**

Reference doc. **Not shipped by `setup.sh`** into consumers (zero token weight there) — a
maintainer/deployment guide. It explains how the toolkit keeps a long-running loop's token cost
down, what ships to do it, and the escalation for when a single session is still too heavy.

## The problem

The loop skills (`/sdlc --queue`, the L9 auto-continue chain in
`scripts/hooks/next-action.sh`) run job→job in **one orchestrator session**. Prompt-cache reads
are cheap *per token* (~0.1× base) but are still billed **per token of the cached prefix on every
turn** — a 150k-token history costs on the order of $0.075/turn on Opus *just to re-read* before any
work happens. Over the hundreds of turns in an 8h loop that is a cost floor that only grows. Caching
lowers the *rate*, never the token *count*; **only shrinking context reduces real cost.**

## Why the main session is the only accumulator (and why compaction is safe here)

The pipeline's actual work already runs in **isolated subagents** that return only short summaries,
so the **orchestrator session is the sole place context piles up.** And every load-bearing piece of
loop state is **externalized to files**:

- per-item envelope `.claude/pipeline/<slug>/run.json` (stage, status, `next_action`, …),
- the `.next-action` sentinel (`docs/SEAM.md`),
- `TASKS.md` (the queue).

So a **lossy compaction/clear of the orchestrator drops only transient chatter** — the loop
re-reads its position from disk on the next action. "The files are the memory." (Anthropic's own
memory-tool guidance says the same thing: *"ASSUME INTERRUPTION: your context window might be reset
at any moment."*)

The reseed hook is wired to the **session-scoped** event (`SessionStart`/`PostCompact`), distinct
from the `SubagentStart`/`SubagentStop` events, so it targets the orchestrator, not the isolated
subagents — and it's fail-soft regardless.

## What ships: the reseed hook (cross-tool)

You **cannot force `/compact` or `/clear`** from a hook/skill/config on any tool, so a policy that
*enforces* "compact at 55%" isn't buildable. But **auto-compaction
already runs on both Claude Code and Codex** near the window limit. The toolkit ships a small hook —
`scripts/hooks/reseed-context.sh` — that makes that auto-compaction **lossless for the loop**: after
a compaction/clear it re-injects a *pointer* to the durable on-disk state (active envelope + sentinel
+ TASKS.md counts) as `additionalContext`, so the orchestrator resumes from files, not from a lossy
summary. It's fail-soft and emits nothing in any repo not running a loop.

### Correction: live context size *is* readable — but measure at the END, not mid-run

An earlier revision claimed "no tool exposes live token usage to a script." Too strong: a hook
is handed `transcript_path`, and the last `usage` row in that JSONL is the context that was on
the wire (`input_tokens + cache_read_input_tokens + cache_creation_input_tokens`). Verified
against a real transcript: `2 + 637769 + 378` -> **638,149 tokens**.

A first attempt used that to warn mid-run at a threshold. **That was wrong**, for three
reasons worth recording so nobody rebuilds it:

1. **Lagging indicator.** By the time the threshold trips, the tokens are spent. It reported
   cost; it never reduced any.
2. **It fired where acting is unsafe.** This very document says the safe reset point is a
   completed-item boundary, never mid-plan. The nag arrived exactly when clearing was the
   wrong move.
3. **It was tuned on the wrong unit.** The audited session was three days and several
   commands. The real unit is *one plan, executed in one fresh session* — the standard
   workflow is to author a plan in one session and execute it in a brand-new one, so context
   never accumulates across that boundary in the first place.

What ships instead is `scripts/hooks/run-cost-report.sh`: at terminal state, once, it prints
turns / average context / peak / cache-read / rough spend. That is a **leading** indicator for
the *next* plan — the only place the number can still change a decision.

**It emits `systemMessage`, not `hookSpecificOutput.additionalContext`.** `systemMessage` is
shown to the human and never enters the model's context, so the report is free. The paid
channel would make a cost report cost tokens, which defeats it. Do not switch it.

**Big runs are not automatically waste.** If the work needs the state, let it run — a 1M window
holds it and cache reads are cheap per token. The waste is *junk* in the orchestrator's
context, not its size: on the audited run, shell traffic (~53%) plus Write/Edit payloads
(~18%) were roughly 71% of it. Delegation (the Stage 2 rule) attacks that; plan size does not.

## Can the loop compact the main session itself, mid-run? No.

There is **no supported way** for a hook, skill, or the agent to *trigger* a `/compact` mid-session on
either tool — so the toolkit does **not** auto-shrink a mid-range orchestrator session. That's also by
design: you don't want a reset dropping live working context in the middle of a single plan (the natural,
safe reset point is a *completed-item boundary*, after state is flushed to disk — not a size threshold
that can fire anywhere). As of mid-2026:

- **A hook can't trigger compaction.** `PreCompact` is gate-only (blocks/observes an already-triggered
  compaction; never initiates one). And no hook event carries token counts, so a hook can't even detect
  "context is large."
- **The agent can't invoke `/compact` itself** — it is explicitly excluded from what the `Skill`
  tool may run (the old `SlashCommand` tool was folded into `Skill`). The tracking request
  (claude-code #19877) is open, unresolved, and not on the roadmap.
- **The threshold can't be scoped to the main session.** `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` applies to the
  main conversation *and every subagent*; Codex's `model_auto_compact_token_limit` is global config only.
- **The one exception — the Agent SDK.** An SDK loop *driver* can dispatch `/compact` between turns as a
  `query({continue:true})` prompt, so "compact after X items" is buildable there (subagents untouched,
  since you compact the main history explicitly). That's a different execution model from the hook-driven
  interactive CLI the skills run under — use the SDK if you truly need programmatic self-compaction.

**What the reseed hook does, then:** it makes whatever compaction *does* happen lossless — Claude's native
auto-compaction near the window max, or a manual `/compact`/`/clear` — by re-pointing at on-disk state. It
cannot *cause* a compaction. So on a large-window model (Sonnet 5 ~967k, Opus 1M) a `--queue` run that
stays well under the ceiling simply never compacts and the hook stays dormant (zero cost). To actually cap
context on such a run, use batch handoff below — not a threshold.

### Last-resort knob: lower the native auto-compact threshold (NOT recommended)
You *can* make the native auto-compaction fire earlier via config, but it's the wrong shape here and stays
**off by default**: it triggers on **size**, so it can fire **mid-plan** (dropping live context), and it
**also lowers subagent thresholds** (no way to exempt them) — a deep fix-loop worker can get compacted
mid-task. Only reach for it if you've measured a win.
- **Claude:** `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` (1–100); on **Opus** it's a silent no-op unless you also
  set `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. `DISABLE_AUTO_COMPACT` turns auto-compaction off.
- **Codex:** `model_auto_compact_token_limit` (top-level config.toml only; clamped ≤90%; no env, no off-switch).

## The real lever for a long queue: batch handoff (opt-in runner)

For a genuinely long `--queue` run, don't fight the main session's growth or try to force compaction —
**bound it by re-launching**. Run a batch of **X** items in one process, then hand off to a **fresh
process** for the next batch. Clean context every X items; state handed off via disk
(`.claude/pipeline/<slug>/run.json` + `.next-action` + `TASKS.md`), which the toolkit already externalizes,
so a cold process reads its position at startup — the reseed hook isn't even needed here. Trigger on
**item count (X)**, not size: the boundary is clean (never mid-plan) and measurable (you can't read live
context size from a script anyway).

**Batching beats fresh-process-*per-item*.** Per-item re-pays the full CLAUDE.md/skills/plugin baseline
*every* item (`N × baseline`); per-batch amortizes it (`N/X × baseline`) while still capping growth at
~X items' worth. Tune X to your per-item footprint. This is the toolkit's **Lever-C** stance — a
self-relaunching headless loop is a **deployment pattern you opt into**, not a shipped skill/daemon (same
reasoning as `docs/AUTONOMOUS-DISCOVERY.md`) — and it carries real operational baggage (headless auth,
permission mode, claude.ai MCP connectors don't load headless, detachment UX). Worth it for an overnight
backlog, not a handful of items.

It reuses the existing `--queue [N]` cap (N = the per-batch size): each fresh process runs `--queue X`,
parks when it hits X, and the runner relaunches until the queue drains.

### The shipped runner: `scripts/loop-runner.sh`
The toolkit ships this as an **opt-in script you run yourself** — `setup.sh` copies it into `scripts/`
(with the rest of the tree), but it is **not** a skill, **not** wired to any hook, and **not** a daemon.

```
bash scripts/loop-runner.sh [--queue X] [--fresh yes|no] [--engine claude|codex] [--model M] [--dry-run]
```
- **X (batch size)** resolves: `--queue X` flag > `.claude/project.json` `pipeline.loop.batch_size` >
  `pipeline.loop.max_items` > **5**. (5–10 is the useful range.)
- **`--fresh no`** runs the whole queue in ONE process (no context reset) — for short queues where a
  reset isn't worth the per-process baseline re-pay.
- **`--dry-run`** prints the batch-1 command and exits — preview it before letting it loose.
- Claude uses `claude -p --allowed-tools "Bash,Read,Write,Edit,Glob,Grep,Skill,…"` (auto-approve list,
  mirroring `AUTONOMOUS-DISCOVERY.md`); Codex uses `codex exec --ephemeral --full-auto`. Neither
  `resume`s — both would reload the full prior transcript and defeat the clean context; state is passed
  by **path** in the prompt. Extra engine flags via `LOOP_RUNNER_EXTRA` (e.g. `--max-budget-usd 5`).
- Batch mode makes **no git commits** (sdlc hands off a validated tree) and stops if a batch makes no
  progress (parked/blocked items are left for `/sdlc-status` to classify). `--lane` mode commits, on its
  own lane branch only (next section).

**⚠ It launches headless agents that edit files and run Bash unattended on the current repo** — review
the allowlist and understand the scope before running. This is the Lever-C operational tradeoff; use it
for a genuinely long backlog, not a handful of items.

> Note: Codex's own "Goal Mode" guidance recommends the *opposite* — keeping related work in one growing
> session. That inherits every limitation above and doesn't solve context bloat; it's OpenAI's default,
> not a fix for this problem.

The opt-in `pipeline.stop_gate` Stop hook (`scripts/hooks/stop-gate.sh`) shares the same hop-bound
shape as L9 auto-continue: it re-runs `test.unit` on every Stop while an `/sdlc` run is
`in_progress`, but only up to `pipeline.loop.max_hops` (default 5) consecutive red runs before it
stands down rather than looping forever on a failure the run can't self-fix.

### Unattended item mode: `loop-runner.sh --lane`
The same script, started by your own cron line, takes `TASKS.md` rows one at a time with no model
deciding whether there is work: most hours nothing happens and nothing is paid for. It replaces
session-only `CronCreate` ticks, which die with their session.

```
bash scripts/loop-runner.sh cron-line [--minute M]   # prints one crontab line; installs nothing
bash scripts/loop-runner.sh --lane [--queue X] [--dry-run]
```
- **A run:** checks the runner allowlist (a dead entry files a `_manual_` row and exits 2), sweeps
  landed `loop-*` lanes and stale git `index.lock` files (`lanes.sh sweep-locks`, unless
  `pipeline.loop.lock_reaper` is false), takes the `orchestrator` lease and exits 0 if it is held, then per row
  (`close-tasks.sh next`, at most `pipeline.loop.max_items`): mark the row `[~]`, open lane
  `loop-<slug>-<attempt>`, start a fresh runner that runs `/sdlc` on the row, and, when it ends green,
  land the lane with `merge-queue.sh`. It ends with one `loop.tick` event and releases the lease, also
  when killed.
- **Tick lock sweep:** `tick.sh run` calls the same `lanes.sh sweep-locks` after it takes its own
  lock and before the model tick, so a lock a killed git left behind cannot hold a lane for a day.
  Where `/proc` shows working directories it removes a lock only when it is empty, over 60 seconds
  old, and no `git` process runs in that worktree (git in other worktrees does not count);
  elsewhere the older 10-minute, no-git-anywhere rule stands, and a non-empty lock is only warned
  about. `merge-queue.sh` also refuses a landing up front (`refused-target-busy`) when the target's
  folder is locked, and with `pipeline.parallel.gate_timeout_s` a hung gate ends as `tests-timeout`
  instead of holding the queue.
- **Git writes:** `/sdlc` and its sub-agents still write nothing. The runner prompt allows one
  `git restore -- TASKS.md`, `git add` and `git commit`, on the runner's own lane branch only;
  `merge-queue.sh` stays the only script that moves the target ref and nothing here pushes. Review the
  local commits in the morning and push them yourself.
- **Failures:** a row that ends with no commit, a conflict or a red gate is counted in
  `.claude/parallel/loop-failures.tsv` (`slug<TAB>count`), goes back to `[ ]` and is retried on the
  next run; at `pipeline.loop.max_row_failures` (default 2) it is tagged `_manual_`. A held merge lease
  or a target dirty on the lane's paths is not a failure: the lane stays and the landing is retried.
- **Questions:** a runner that needs the operator writes `.claude/parallel/loop-questions/<slug>.md`;
  the run turns it into one `_manual_` row.
- **Overseer:** `pipeline.loop.overseer` names a session to send one line (landed, parked, questions,
  next row). It reaches only a session on the same machine, and a session in a stricter permission mode
  holds the message for approval; a failed send only logs.
- **Liveness:** `lanes.sh doctor` has a `loop` check (warns at 3 hours without a tick, fails on a
  `loop-runner` lease expired over an hour) and `/sdlc-status` prints a `Loop:` line.

## Overseer rotation keeps its name

`/session-handoff --overseer` writes `.claude/parallel/overseer-handoff.pending` through
`handoff-state.sh overseer-mark`, and a second `SessionStart` entry (`startup|clear`, Claude only)
runs `scripts/hooks/overseer-handoff.sh`. Why it is shaped this way:

- A fresh overseer session easily starts unnamed, and messages addressed to the overseer by name
  then miss it. A bare `/clear` keeps the session name; a new session needs `claude -n <name>`.
- The hook matches `session_title` (present on SessionStart stdin once a session has a name). A
  title equal to the marker's name is the overseer: it gets a pointer. No title yet gets a
  human-only `systemMessage` rename hint, which costs no model tokens. Any other title is some
  other session and gets nothing.
- The hook never deletes the marker. `overseer-claim` does, so a take-over the model never
  performed (a crash, a declined prompt) leaves the marker for the next start; a marker older
  than 24 hours, by its JSON time, is ignored.
- The command carries no arguments because `sync-global.sh` matches hook commands by script
  basename at end of line; an argument would break its dedup and uninstall.
- No marker means one file test and exit, before any interpreter probe or stdin read, so ordinary
  session starts pay nothing. It is a separate entry from the reseed hook so the reseed's
  `compact|clear` behaviour and state are untouched.
- Copilot and Codex have no SessionStart hook and no `claude -n`: there `--overseer` writes the
  marker and prints the hand-off only.

## See also
- `docs/SEAM.md` — the `.next-action` seam the Stop hook surfaces / the reseed hook points at.
- `docs/AUTONOMOUS-DISCOVERY.md` — the sibling docs-only "Claude as a scheduled worker" pattern.
- `docs/gap-analysis/04-BACKLOG-LOOP.md` — Lever C (unattended worker) rationale.
