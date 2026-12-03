#!/usr/bin/env bash
# brainstorm-toolkit -- deterministic citation check for a plan draft.
#
# WHY THIS IS A SCRIPT: a plan that cites a file, a line or a dated decision that does not exist
# sends every later stage after the wrong code. Prose ("open every path:line before writing")
# is followed unevenly; whether a path exists and whether a line number is inside the file are
# facts a script settles. Whether the cited line SAYS what the plan claims stays a model check.
#
#   plan-cites.sh check <plan-file> [--decisions DECISIONS.md]
#     Reads backticked spans in the plan. A span that looks like a repo path (contains `/`, or is
#     a bare name that exists at the repo root), optionally with `:N` or `:N-M`, is checked:
#     the path must exist and N/M must be inside the file. On a line that mentions the decision
#     log (DECISIONS or "decision log"), every YYYY-MM-DD date must appear in the decisions file.
#     Prints {checked, missing:[{ref,plan_line}], bad_line:[{ref,plan_line,lines}],
#     bad_decision:[{date,plan_line}]} on stdout. A missing path may be a file the plan creates:
#     the caller decides. Read-only. Exits 0 always (2 on usage errors).
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
SUBCMD="${1:-}"
[ "$#" -gt 0 ] && shift
PLAN=""; DFILE="DECISIONS.md"
USAGE="usage: plan-cites.sh check <plan-file> [--decisions DECISIONS.md]"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --decisions)
      if [ "$#" -lt 2 ]; then echo "plan-cites.sh: $1 needs a value" >&2; echo "$USAGE" >&2; exit 2; fi
      DFILE="$2"; shift 2 ;;
    -*) echo "plan-cites.sh: unknown argument: $1" >&2; exit 2 ;;
    *) if [ -z "$PLAN" ]; then PLAN="$1"; shift; else echo "plan-cites.sh: extra argument: $1" >&2; exit 2; fi ;;
  esac
done
if [ "$SUBCMD" != "check" ] || [ -z "$PLAN" ]; then echo "$USAGE" >&2; exit 2; fi
if [ ! -f "$PLAN" ]; then echo "plan-cites.sh: no such plan file: $PLAN" >&2; exit 2; fi
PYCORE="$(mktemp)"
trap 'rm -f "$PYCORE"' EXIT
cat > "$PYCORE" <<'PYEOF'
import json, os, re, sys

plan, dfile = sys.argv[1], sys.argv[2]
SPAN = re.compile(r'`([^`\n]+)`')
REF = re.compile(r'^([A-Za-z0-9_.~/-]+?)(?::(\d+)(?:-(\d+))?)?$')
DATE = re.compile(r'\b(\d{4}-\d{2}-\d{2})\b')
DLOG = re.compile(r'DECISIONS|decision log', re.I)

def line_count(p):
    try:
        with open(p, 'rb') as f:
            return sum(1 for _ in f)
    except OSError:
        return None

try:
    with open(dfile, encoding='utf-8', errors='replace') as f:
        decisions = f.read()
except OSError:
    decisions = None

checked, missing, bad_line, bad_decision, seen = 0, [], [], [], set()
with open(plan, encoding='utf-8', errors='replace') as f:
    plan_lines = f.read().splitlines()
for no, text in enumerate(plan_lines, 1):
    for span in SPAN.findall(text):
        span = span.strip()
        if '<' in span or '*' in span or '://' in span or span.startswith(('-', '~', '/')):
            continue
        m = REF.match(span)
        if not m:
            continue
        path, a, b = m.group(1), m.group(2), m.group(3)
        if '/' not in path:
            # A bare name is checked only when it exists at the root: `models.py` may live anywhere.
            if not (('.' in path) and os.path.isfile(path) and a):
                continue
        path = path.rstrip('/')
        key = (span, no)
        if key in seen:
            continue
        seen.add(key)
        checked += 1
        if not os.path.exists(path):
            missing.append({'ref': span, 'plan_line': no})
            continue
        if a and os.path.isfile(path):
            n = line_count(path)
            hi = int(b or a)
            if n is not None and (int(a) < 1 or hi > n):
                bad_line.append({'ref': span, 'plan_line': no, 'lines': n})
    if decisions is not None and DLOG.search(text):
        for d in DATE.findall(text):
            checked += 1
            if d not in decisions:
                bad_decision.append({'date': d, 'plan_line': no})
print(json.dumps({'checked': checked, 'missing': missing, 'bad_line': bad_line,
                  'bad_decision': bad_decision}, ensure_ascii=False))
PYEOF
bash "$SELF_DIR/py.sh" "$PYCORE" "$PLAN" "$DFILE"
exit 0
