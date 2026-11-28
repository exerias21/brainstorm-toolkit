#!/usr/bin/env bash
# brainstorm-toolkit — Stop hook: keep .claude/HANDOFF.md current.
#
# A handoff written by hand at the end of a session is written from memory, after the
# context that mattered is gone. This hook regenerates it (scripts/handoff-state.sh) from
# durable state whenever that state moved, so a fresh or compacted session always has a
# true, bounded snapshot to read. It writes only a gitignored file.
#
# ON by default; pipeline.handoff.refresh: false turns it off. It does nothing in a repo
# that has no TASKS.md, no .claude/pipeline and no .claude/project.json, so a plugin that
# is merely enabled does not leave files in an unrelated repo.
#
# Regenerates when a signature of the inputs differs from .claude/.handoff-sig, or when
# HANDOFF.md is missing. The signature covers the pipeline run.json files, the worktree
# list (lanes), HEAD, TASKS.md, DECISIONS.md and .claude/.next-action, and deliberately never
# HANDOFF.md itself or the signature file. A vanished or half-written input is skipped.
#
# Silent: no output, every no-op and every error exits 0.
set -u

[ -t 0 ] || cat >/dev/null 2>&1 || true

PROJ="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi
CFG="$PROJ/.claude/project.json"
if [ -f "$CFG" ]; then
  # Fast off-switch in plain shell. The key name is specific enough that a stray match
  # elsewhere in project.json is not a realistic way to disable this by accident.
  tr -d '\r\n\t ' < "$CFG" 2>/dev/null | grep -Eq '"handoff":\{[^{}]*"refresh":false' && exit 0
fi
[ -f "$CFG" ] || [ -f "$PROJ/TASKS.md" ] || [ -d "$PROJ/.claude/pipeline" ] || exit 0

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || exit 0
STATE="$HERE/../handoff-state.sh"
[ -f "$STATE" ] || exit 0

OUT="$PROJ/.claude/HANDOFF.md"
SIGF="$PROJ/.claude/.handoff-sig"

sig="$(
  {
    for f in "$PROJ"/.claude/pipeline/*/run.json "$PROJ/TASKS.md" "$PROJ/DECISIONS.md" "$PROJ/.claude/.next-action"; do
      [ -f "$f" ] || continue
      printf '%s\n' "$f"
      cat "$f" 2>/dev/null | tr -d '\r' || true
    done
    git -C "$PROJ" rev-parse HEAD 2>/dev/null || true
    git -C "$PROJ" worktree list --porcelain 2>/dev/null | tr -d '\r' || true
  } | cksum 2>/dev/null
)" || exit 0
[ -n "$sig" ] || exit 0

old=""
[ -f "$SIGF" ] && old="$(tr -d '\r' < "$SIGF" 2>/dev/null | head -n 1)"
if [ -f "$OUT" ] && [ "$sig" = "$old" ]; then exit 0; fi

# handoff-state.sh resolves its own interpreter and renames a temp file into place.
bash "$STATE" --root "$PROJ" --out "$OUT" >/dev/null 2>&1 || exit 0
[ -f "$OUT" ] || exit 0

mkdir -p "$PROJ/.claude" 2>/dev/null || exit 0
printf '%s\n' "$sig" > "$SIGF.tmp" 2>/dev/null && mv -f "$SIGF.tmp" "$SIGF" 2>/dev/null
exit 0
