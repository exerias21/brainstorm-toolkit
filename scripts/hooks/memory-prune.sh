#!/usr/bin/env bash
# brainstorm-toolkit — Stop hook: keep DECISIONS.md and GOTCHAS.md small.
#
# Both files are read into context on demand (and DECISIONS.md is pointed at after every
# compaction), so entries that no longer earn their tokens are a standing cost. This hook
# moves them to `<stem>.archive.md` beside the file through scripts/record-decision.sh
# prune and scripts/gotcha-prune.sh. Nothing is deleted.
#
# INERT unless .claude/project.json sets pipeline.memory.prune to "archive". Default off:
# in a consumer repo these files are tracked, and a hook that edits them unasked would
# surprise. The scripts also run on demand, with no hook.
#
# Cheap first: the plain-shell fast path exits before any interpreter is resolved, and a
# count (DECISIONS.md headings over the limit, or the oldest older than the cutoff; a
# `**Status**: resolved` line in GOTCHAS.md) gates the real work. Gotcha `**Paths**:`
# globs need a walk of the tree, so that check runs at most once a day.
#
# Reports what moved as `systemMessage` (shown to the human, never added to the model's
# context). Every no-op and every error exits 0.
set -u

[ -t 0 ] || cat >/dev/null 2>&1 || true

PROJ="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi
CFG="$PROJ/.claude/project.json"
[ -f "$CFG" ] || exit 0
grep -Eq '"prune"[[:space:]]*:[[:space:]]*"archive"' "$CFG" 2>/dev/null || exit 0
DEC="$PROJ/DECISIONS.md"; GOT="$PROJ/GOTCHAS.md"
[ -f "$DEC" ] || [ -f "$GOT" ] || exit 0

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || exit 0
SCRIPTS="$HOOK_DIR/.."
# shellcheck source=./_pyresolve.sh
. "$HOOK_DIR/_pyresolve.sh"
PY="$(hooks_resolve_python "$PROJ")" || PY=""
[ -n "$PY" ] || exit 0

# One interpreter call: the key must really sit at pipeline.memory.prune (the grep above
# is only the fast gate), plus the two limits and the cutoff date.
LIM="$("$PY" - "$CFG" <<'PY' 2>/dev/null
import json, sys
from datetime import datetime, timedelta, timezone
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        cfg = json.load(fh)
    mem = cfg["pipeline"]["memory"]
    if mem.get("prune") != "archive":
        sys.exit(0)
except Exception:
    sys.exit(0)


def num(v, d):
    return v if isinstance(v, int) and not isinstance(v, bool) and v > 0 else d


mx, days = num(mem.get("decisions_max"), 60), num(mem.get("decisions_days"), 180)
cut = (datetime.now(timezone.utc) - timedelta(days=days)).strftime("%Y-%m-%d")
print(mx, days, cut)
PY
)" || LIM=""
LIM="${LIM%$'\r'}"
[ -n "$LIM" ] || exit 0
read -r MAXN DAYS CUTOFF <<<"$LIM"
[ -n "${CUTOFF:-}" ] || exit 0

MSG=""
CHANGED=""
run_prune() { # <label> <archive basename> <command...>
  local label="$1" arch="$2" out; shift 2
  out="$("$@" 2>/dev/null | tr -d '\r')" || return 0
  case "$out" in
    pruned:*) MSG="${MSG}${MSG:+; }${label} ${out#pruned: }"; CHANGED="${CHANGED}${CHANGED:+, }${label}.md, ${arch}" ;;
  esac
}

if [ -f "$DEC" ]; then
  _n="$(grep -c '^## [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' "$DEC" 2>/dev/null || true)"; _n="${_n:-0}"
  _old="$(grep -o '^## [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' "$DEC" 2>/dev/null | cut -c4- | sort | head -n 1 || true)"
  if [ "$_n" -gt "$MAXN" ] 2>/dev/null || { [ -n "$_old" ] && [ "$_old" \< "$CUTOFF" ]; }; then
    [ -f "$SCRIPTS/record-decision.sh" ] && \
      run_prune DECISIONS DECISIONS.archive.md env BRAINSTORM_PYTHON="$PY" bash "$SCRIPTS/record-decision.sh" prune --file "$DEC" --max "$MAXN" --days "$DAYS"
  fi
fi

if [ -f "$GOT" ] && [ -f "$SCRIPTS/gotcha-prune.sh" ]; then
  _go=""
  grep -Eiq '^\*\*Status\*\*:[[:space:]]*resolved' "$GOT" 2>/dev/null && _go=1
  if [ -z "$_go" ] && grep -q '^\*\*Paths\*\*:' "$GOT" 2>/dev/null; then
    _stamp="$PROJ/.claude/pipeline/.memory-prune-stamp"
    if [ ! -f "$_stamp" ] || [ -n "$(find "$_stamp" -mmin +1440 2>/dev/null)" ]; then
      _go=1
      mkdir -p "$PROJ/.claude/pipeline" 2>/dev/null && : > "$_stamp" 2>/dev/null
    fi
  fi
  [ -z "$_go" ] || \
    run_prune GOTCHAS GOTCHAS.archive.md env BRAINSTORM_PYTHON="$PY" bash "$SCRIPTS/gotcha-prune.sh" --file "$GOT" --root "$PROJ"
fi

[ -n "$MSG" ] || exit 0
M="memory-prune: moved ${MSG} (changed: ${CHANGED})" "$PY" -c 'import json, os; print(json.dumps({"systemMessage": os.environ["M"]}))' 2>/dev/null
exit 0
