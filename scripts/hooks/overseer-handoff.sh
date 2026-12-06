#!/usr/bin/env bash
# brainstorm-toolkit — overseer-handoff hook (Claude Code SessionStart, matcher "startup|clear").
#
# `/session-handoff --overseer` leaves .claude/parallel/overseer-handoff.pending (JSON: the
# note's repo-relative path, the overseer's name, a time). A fresh overseer session often
# starts unnamed, and then messages addressed to it by name miss it, so this hook checks
# the new session against that marker:
#   - session_title equals the marker's name -> additionalContext pointing at the note, the
#     inbox and `handoff-state.sh overseer-claim` (the model's cue to take over);
#   - no session_title yet                    -> a systemMessage rename hint (human only);
#   - any other title, a marker older than 24 h, a missing note or a nameless marker -> nothing.
# It never deletes the marker (overseer-claim does) and never touches the reseed hook's state.
#
# Cost when no marker exists: one file test. That check runs BEFORE any interpreter probe or
# stdin read, so every ordinary session start pays nothing. Fail-soft: every error exits 0.
set -u

PROJ="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi

MARKER=".claude/parallel/overseer-handoff.pending"
[ -f "$PROJ/$MARKER" ] || exit 0

# A bare interactive TTY (manual debug run, no piped input) would block on the stdin read.
[ -t 0 ] && exit 0

# shellcheck source=./_pyresolve.sh
. "$(dirname "${BASH_SOURCE[0]:-$0}")/_pyresolve.sh"
PY="$(hooks_resolve_python "$PROJ")" || PY=""
[ -n "$PY" ] || exit 0

input="$(cat 2>/dev/null || true)"
cd "$PROJ" 2>/dev/null || exit 0

printf '%s' "$input" | "$PY" -c '
import json, os, sys, time

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        m = json.load(fh)
    try:
        ev = json.load(sys.stdin)
    except Exception:
        ev = {}
    name = str(m.get("name") or "")
    note = str(m.get("note") or "")
    written = float(m.get("written_at") or 0)
    title = str(ev.get("session_title") or "") if isinstance(ev, dict) else ""
    if not name or not note or written <= 0 or time.time() - written > 24 * 3600:
        raise SystemExit
    if not os.path.isfile(note):
        raise SystemExit
    if title == name:
        msg = ("[brainstorm-toolkit overseer hand-off] This session is the overseer \"" + name + "\" and a hand-off "
               "is pending. Read " + note + ", then .claude/parallel/overseer-inbox.md from the line after the "
               "number in .claude/parallel/overseer-inbox.cursor, then run: bash scripts/handoff-state.sh overseer-claim")
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": msg}}))
    elif not title:
        print(json.dumps({"systemMessage": "An overseer hand-off is pending for \"" + name + "\". "
                          "Name this session so messages reach it: /rename " + name}))
except SystemExit:
    pass
except Exception:
    pass
' "$MARKER" 2>/dev/null
exit 0
