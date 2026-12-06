# The `.next-action` seam — contract

> **✓ Live contract — current and maintained.**

The `.claude/.next-action` sentinel is the cross-skill handoff channel: a skill that
finishes writes what should happen next, and the Stop hook
(`scripts/hooks/next-action.sh`) surfaces it once. This page is the canonical contract now
that the channel is **multi-slot and structured** (gap-analysis Lever A). Referenced from the
hook header and every writer skill.

## Format — one entry per line

The file is **append-friendly**: one entry per line, each either a JSON object or a bare
command string.

```
{"cmd": "/gotcha [Testing] eval fixture drift", "source": "sdlc", "confirm": false}
{"cmd": "/sdlc plans/brainstorm-radius.md", "source": "brainstorm", "confirm": false}
{"cmd": "/sdlc plans/big-feature.md",            "source": "brainstorm", "confirm": true}
/gotcha [Legacy] a bare command line still works
```

| Field | Meaning |
|---|---|
| `cmd` (required) | the slash-command to surface / run |
| `source` | the skill that wrote it (provenance; for dedup/debugging) |
| `confirm` | `true` ⇒ a human must approve before running: anything hard to reverse, such as a command that writes git history. A human reader can ignore it; a future auto-continue consumer **must** honor it. |

**Backward compatibility:** a line that does not parse as a JSON object is treated as a bare
`cmd` (the legacy single-slot format). Old writers and hand-written lines keep working.

## Writer protocol

- **Append, never overwrite** (`>>`, not `>`) — so independent sources coexist instead of
  racing for one slot (the old "only if absent — outermost run wins" rule is gone; the gotcha
  seam and a pipeline handoff now both land).
- **Dedup by `cmd`** — the command is the action; `source` is provenance, not identity. Append
  only if no existing line's `cmd` field already matches — matching on the exact line (including
  `source`) is the bug this replaced: two writers proposing the same command with different
  `source` values both appended, since the lines differed by `source` alone.
  ```sh
  cmd='/sdlc plans/foo.md'
  # -F (fixed string) so a cmd containing regex metacharacters (a plan path's
  # `.md`, say) can never be misread as a pattern; -e twice covers both
  # `"cmd":"x"` and `"cmd": "x"` spacings without needing to escape anything.
  grep -qF -e "\"cmd\":\"$cmd\"" -e "\"cmd\": \"$cmd\"" .claude/.next-action 2>/dev/null \
    || echo "{\"cmd\":\"$cmd\",\"source\":\"brainstorm\",\"confirm\":false}" >> .claude/.next-action
  ```
- **Set `confirm:true`** for any command that writes git history or is otherwise hard to
  reverse. Default `false`. No toolkit skill writes git history unprompted — `/sdlc` stops at
  the edge of git — so this mainly guards commands you add.
- **Never write a bare, argument-less command** (e.g. a lone `/gotcha`) — always include the
  drafted argument.

Current writers: `/brainstorm` (pipeline handoff), `/sdlc` + `/task` (gotcha seam),
`/repo-health` (highest-impact suggestion). Three-way-sync: the canonical skill, its
copilot/codex overlays, and this page move together.

**No-hook nudge (SEAM2).** A sentinel is *inert* until a Stop hook reads it — and in a repo
that uses the plugin but never ran `setup.sh`/`/repo-onboarding`, no hook is wired, so the
line goes nowhere silently. After writing a sentinel, do a best-effort check and nudge if
nothing will surface it (SEAM1-aware — the plugin cache counts as "wired"):

```sh
grep -rlqs 'next-action' .claude/settings.json ~/.claude/settings.json .github/hooks/ \
  ~/.claude/plugins/ 2>/dev/null \
  || echo "Note: next-action written, but no Stop hook is installed to surface it — enable the brainstorm-toolkit plugin (it now ships the hook, SEAM1) or run setup.sh / /repo-onboarding, else the 'Next: …' hint won't appear."
```

## Reader protocol — peek vs consume

- **The Stop hook is the ONLY consumer.** It prints every pending line as `Next: <cmd>` (with
  `(confirm before running)` appended when `confirm:true`), then deletes the whole file —
  fire-once, per file.
- **Every other reader must PEEK** — read without deleting. `/sdlc-status` inspects the
  pending action to fold it into its output; if it consumed the line, the hook would have
  nothing to surface at the next Stop. A second consumer eats the hint before the user sees it.
- **The reader also dedups by `cmd`**, on top of the writer-side check above — a defense against
  a duplicate that slipped past a writer that skipped (or mis-implemented) its own dedup. It also
  drops any entry whose plan/target file no longer exists (a stale pointer left over from a run
  that already finished or was abandoned some other way), before printing or counting anything.
- **A parked seam announces itself.** If, after dedup and staleness-dropping, more than one
  distinct action is still pending, the hook prints `⚠ N actions pending — seam parked` alongside
  the individual `Next: <cmd>` lines. Before this, duplicates could accumulate silently (the file
  reached 5 pending lines in one observed run) and the loop-closing mechanism went dead with
  nothing to show for it — a parked hook looked identical to a hook with nothing to say. The
  warning is what makes that state visible instead of silent.

## Single-blocker contract

Stop hooks run in **parallel** — `hooks.json` array order is documentation, not precedence —
so at most one hook should return `decision: block` per Stop event. `next-action.sh` is the only
hook that can ever emit `decision: block`, and only from inside its own opt-in auto-continue path
(guarded on `pipeline.loop.auto_continue: true`, see below) — with that knob unset, `next-action.sh`
never blocks, full stop.

Mutual exclusivity is therefore enforced **at the config level**: the opt-in
`scripts/hooks/stop-gate.sh` (a red `test.unit` during an in-progress `/sdlc` run) stands down — a
`systemMessage`, never `decision: block` — whenever `pipeline.loop.auto_continue` is `true`. That
makes the one condition under which `next-action.sh` might block exactly the condition under which
`stop-gate.sh` cannot, deterministically, with no dependency on which of two parallel hook
processes reads or deletes a sentinel file first. `stop-gate.sh` also still PEEKs the
`.next-action` file and stands down when a sentinel is pending; that peek is a secondary courtesy
for when `auto_continue` is off (it avoids a redundant test run right before a hint is about to
fire) and is not what the mutual-exclusion guarantee rests on.

Two things this contract does **not** claim: `next-action.sh` tracks its own separate
`.claude/.auto-continue-hops` budget (distinct from `stop-gate.sh`'s `.claude/.stop-gate-hops`),
and `next-action.sh` does not read `stop_hook_active` at all — that escape hatch is
`stop-gate.sh`'s own, unrelated to the single-blocker contract above.

## Cross-tool

- **Claude Code, Copilot, AND Codex** all have a `Stop` hook — wired via
  `.claude/settings.json`, `.github/hooks/next-action.json`, and **`.codex/hooks.json`**
  respectively. Codex's Stop hook uses the same `systemMessage` / `decision:block` contract
  (learn.chatgpt.com/docs/hooks). The plugin ships it (SEAM1); `setup.sh` wires it for
  copy-installs.
  **`decision`/`reason` vs `continue`/`stopReason` — do not swap these.** Codex `Stop` accepts
  both pairs and they do OPPOSITE things: `continue:false` + `stopReason` *halts* the turn,
  while `decision:"block"` + `reason` is the one that *continues* it ("it tells Codex to
  continue and automatically creates a new continuation prompt that acts as a new user prompt,
  using your `reason` as that prompt text"). Auto-continue therefore wants `decision`/`reason`,
  which is what `next-action.sh` emits. Recorded because the opposite reading was filed as a
  latent bug and would have "fixed" the working field into the halting one (verified against the
  docs 2026-09-12). Two Codex caveats: project-local `.codex/` hooks fire only once the user
  **trusts** the directory (`/hooks`), and Codex may run the hook from a subdirectory, so the
  script path resolves via the git top-level.
- **Inline fallback** — writers still ALSO print `Next: <cmd>` inline (useful on Codex before
  the hook is trusted, or on any runtime with no hook wired) so the handoff never silently
  vanishes.

## Auto-continue (Lever C / L9) — OPT-IN, default off

With `pipeline.loop.auto_continue: true` in `.claude/project.json`, on **Claude Code or Codex**
(both honor the Stop-hook `decision:block` contract), the Stop hook stops *printing* the next
action and starts *executing* it: it returns
`{"decision":"block","reason":"Continue with: <cmd>"}`, which feeds `<cmd>` back to the model
as its next instruction. The session becomes the loop; the sentinel is its program counter.

Guardrails (all enforced in `next-action.sh`, all non-negotiable):
1. **Opt-in** — unset knob ⇒ unchanged print behavior. Nothing auto-runs by default.
2. **Never a `confirm:true` action** — anything hard to reverse (a git write, a deploy) always
   parks to a printed hint. This is why every writer must set `confirm` honestly.
3. **Single action only** — if more than one *distinct* action (post-dedup) is pending, the hook
   parks (prints, with the `⚠ N actions pending — seam parked` depth warning above). It never
   guesses which of several to execute.
4. **Hop budget** — `pipeline.loop.max_hops` (default 5), tracked in
   `.claude/.auto-continue-hops`, decremented per hop; at 0 the loop parks. Bounds a runaway
   `brainstorm → pipeline → gotcha → …` chain exactly like the 3-iteration fix budget bounds a
   fix loop. Reset whenever the chain ends in a print.
5. **Runtime must support `decision:block`** — gated on `CLAUDE_PROJECT_DIR` (Claude) or a
   `CODEX_*` env (Codex; both honor `decision:block`). Copilot's block-equivalent is unverified,
   so it stays print-only. (The Codex env marker should be confirmed on a real install; if it
   doesn't match, auto-continue safely falls back to print.)

## Deliberately NOT here (deferred)

- **Unattended worker** (Lever C / L12) — a daemon polling the queue headlessly. Stays a
  documented deployment pattern in `docs/` (see `AUTONOMOUS-DISCOVERY.md`), not a shipped skill.

## Related — loop context hygiene

A companion cross-tool hook, `scripts/hooks/reseed-context.sh`, is wired to the post-reset event
(Claude `SessionStart` matcher `compact|clear`, plus a separate `startup|clear` entry for the overseer hand-off hook; Codex `PostCompact`). After the orchestrator session
is compacted/cleared mid-loop it re-injects a pointer to the durable on-disk state (envelope +
this sentinel + `TASKS.md`) so aggressive auto-compaction stays lossless for a long `--queue`/
auto-continue run. Contract + the config knobs + the fresh-process escalation: `docs/LOOP-HYGIENE.md`.
