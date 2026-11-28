#!/usr/bin/env bash
# brainstorm-toolkit — write .claude/HANDOFF.md: a fixed-size snapshot of durable state.
#
# Regenerated, never appended, so it cannot grow. Built only from things on disk or in
# git: the branch and last commits, in-progress pipeline runs (with how long each has been
# quiet), open lane worktrees, TASKS.md counts and its [~] rows, the newest DECISIONS
# titles, the pending .next-action, and a paste-ready prompt. At most 60 lines. A source
# that fails shows `n/a`. Prose session knowledge stays out: decisions belong in
# DECISIONS.md and pitfalls in GOTCHAS.md.
#
# Usage:  bash scripts/handoff-state.sh [--root <dir>] [--out <file>]
# Prints the file path on success. Written through a temp file in the same folder, then
# renamed. Every failure exits 0 with nothing written.
set -u

ROOT=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:-}"; shift 2 || break ;;
    --out) OUT="${2:-}"; shift 2 || break ;;
    -h|--help)
      echo "Usage: bash scripts/handoff-state.sh [--root <dir>] [--out <file>]"
      echo "Regenerates .claude/HANDOFF.md (or --out) from durable state and prints its path."
      exit 0 ;;
    *) shift ;;
  esac
done

PROJ="${ROOT:-${CLAUDE_PROJECT_DIR:-}}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi
[ -d "$PROJ" ] || exit 0
[ -n "$OUT" ] || OUT="$PROJ/.claude/HANDOFF.md"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || exit 0
# shellcheck source=./hooks/_pyresolve.sh
. "$HERE/hooks/_pyresolve.sh"
PY="$(hooks_resolve_python "$PROJ")" || PY=""
[ -n "$PY" ] || exit 0

"$PY" - "$PROJ" "$OUT" <<'PY' || true
import glob, json, os, re, subprocess, sys
from datetime import datetime, timezone

proj, out = sys.argv[1], sys.argv[2]
MAX_LINES = 60
NA = "n/a"


def git(*args):
    try:
        r = subprocess.run(["git", "-C", proj, *args], capture_output=True, timeout=5)
        if r.returncode != 0:
            return None
        return r.stdout.decode("utf-8", "replace").replace("\r", "").strip("\n")
    except Exception:
        return None


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read().replace("\r\n", "\n").replace("\r", "\n")
    except Exception:
        return None


def clip(s, n):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[: n - 1] + "…"


now = datetime.now(timezone.utc)
lines = ["# Handoff snapshot", "",
         f"Regenerated {now.strftime('%Y-%m-%dT%H:%M:%SZ')} from durable state. Do not edit; do not append."]

# Branch + commits
branch = git("rev-parse", "--abbrev-ref", "HEAD")
dirty = git("status", "--short")
lines += ["", "## Git"]
lines.append(f"- branch: {branch or NA}" + (f", {len([l for l in dirty.split(chr(10)) if l])} uncommitted path(s)" if dirty else ""))
log = git("log", "-5", "--format=%h %s")
if log:
    lines += [f"- {clip(l, 100)}" for l in log.split("\n")[:5]]
else:
    lines.append(f"- commits: {NA}")

# In-progress pipeline runs
lines += ["", "## Runs in progress"]
runs = []
for env in sorted(glob.glob(os.path.join(proj, ".claude", "pipeline", "*", "run.json"))):
    raw = read(env)
    try:
        d = json.loads(raw) if raw is not None else None
    except Exception:
        d = None
    if not isinstance(d, dict) or d.get("status") != "in_progress":
        continue
    slug = str(d.get("feature_slug") or d.get("slug") or os.path.basename(os.path.dirname(env)))
    quiet = NA
    try:
        ts = datetime.fromisoformat(str(d.get("updated_at")).replace("Z", "+00:00"))
        if ts.tzinfo is None:
            ts = ts.replace(tzinfo=timezone.utc)
        quiet = f"{max(0, int((now - ts).total_seconds() // 60))}m"
    except Exception:
        pass
    runs.append(f"{slug} stage {d.get('stage') or NA}, quiet {quiet}")
lines += [f"- {clip(r, 100)}" for r in runs[:6]] or ["- none"]
if len(runs) > 6:
    lines.append(f"- ... {len(runs) - 6} more")

# Open lanes: linked worktrees on a lane/ branch
lines += ["", "## Open lanes"]
wt = git("worktree", "list", "--porcelain")
lanes = []
if wt is None:
    lanes = None
else:
    path = ""
    for l in wt.split("\n"):
        if l.startswith("worktree "):
            path = l[9:]
        elif l.startswith("branch refs/heads/lane/"):
            lanes.append(f"{l[len('branch refs/heads/'):]} at {os.path.basename(path)}")
if lanes is None:
    lines.append(f"- {NA}")
else:
    lines += [f"- {clip(x, 100)}" for x in lanes[:6]] or ["- none"]
    if len(lanes) > 6:
        lines.append(f"- ... {len(lanes) - 6} more")

# TASKS.md
lines += ["", "## Tasks"]
tasks = read(os.path.join(proj, "TASKS.md"))
nxt_row = ""
if tasks is None:
    lines.append(f"- TASKS.md: {NA}")
else:
    rows = [l for l in tasks.split("\n") if re.match(r"^- \[[ ~xX]\]", l)]
    op = sum(1 for l in rows if l.startswith("- [ ]"))
    ip = [l for l in rows if l.startswith("- [~]")]
    dn = sum(1 for l in rows if l.startswith(("- [x]", "- [X]")))
    lines.append(f"- {op} open, {len(ip)} in progress, {dn} done")
    lines += [f"- [~] {clip(l[6:], 150)}" for l in ip[:5]]
    if len(ip) > 5:
        lines.append(f"- ... {len(ip) - 5} more in progress")
    for l in rows:
        if l.startswith("- [ ]") and "_manual_" not in l:
            nxt_row = clip(l[6:], 100)
            break
    if ip:
        nxt_row = clip(ip[0][6:], 100)

# DECISIONS titles
lines += ["", "## Newest decisions"]
dec = read(os.path.join(proj, "DECISIONS.md"))
if dec is None:
    lines.append(f"- DECISIONS.md: {NA}")
else:
    heads = [l[3:] for l in dec.split("\n") if re.match(r"^## \d{4}-\d\d-\d\d", l)]
    lines += [f"- {clip(h, 120)}" for h in heads[-3:][::-1]] or ["- none"]

# Pending next action (read, never consumed)
lines += ["", "## Pending next action"]
sent = read(os.path.join(proj, ".claude", ".next-action"))
cmds = []
for l in (sent or "").split("\n"):
    l = l.strip()
    if not l:
        continue
    try:
        o = json.loads(l)
        l = str(o.get("cmd") or l) if isinstance(o, dict) else l
    except Exception:
        pass
    cmds.append(l)
lines += [f"- {clip(c, 140)}" for c in cmds[:3]] or ["- none"]
nxt = cmds[0] if cmds else nxt_row

# Paste-ready prompt
try:
    rel_out = os.path.relpath(out, proj).replace("\\", "/")
    if rel_out.startswith(".."):
        rel_out = out
except Exception:
    rel_out = out
flight = "; ".join(runs[:2] + (lanes or [])[:2]) or "none"
lines += ["", "## Paste into the next session", "```",
          f"Read {rel_out}. In flight: {clip(flight, 160)}. Next: {clip(nxt or 'none', 120)}. First command: /sdlc-status",
          "```"]

if len(lines) > MAX_LINES:
    # Keep the head and the closing prompt block; the sections above it are already bounded.
    lines = lines[: MAX_LINES - 5] + ["- ... truncated"] + lines[-4:]

try:
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    tmp = out + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as fh:
        fh.write("\n".join(lines) + "\n")
    os.replace(tmp, out)
    print(out)
except Exception:
    pass
PY
exit 0
