#!/usr/bin/env bash
# brainstorm-toolkit — PreToolUse(Edit|Write) hook: put the gotchas that cover a file in
# context when that file is about to be touched.
#
# The gotcha skill used to say "read GOTCHAS.md before writing code". A model that has
# not read the file cannot know which entry applies, and nothing noticed when it skipped
# the read. This hook is the deterministic layer behind that sentence: it matches the
# target path against the entries and injects the few that apply, as additionalContext.
#
# INERT unless .claude/project.json sets pipeline.gotchas.inject to true. Claude only.
#
# Matching: an entry's `**Paths**:` line (comma-separated globs) decides when it has one;
# an entry without one matches on the backticked repo paths in its body. Headings are
# topics here, not folders, so they never match. At most three entries per call, each the
# `###` title plus its `**Fix**:` line (or its first 600 characters when it has none).
#
# Once per session: .claude/.gotcha-seen holds the session id on its first line and the
# titles already shown after it. A new session id resets it, and reseed-context.sh deletes
# it after a compact/clear because compaction drops what was injected.
#
# Fails open: every no-op and every error exits 0 with no output.
set -u
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

PROJ="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi
CFG="$PROJ/.claude/project.json"
# Fast exit in plain shell, before any interpreter is resolved: the key must be present.
[ -f "$CFG" ] || exit 0
grep -Eq '"inject"[[:space:]]*:[[:space:]]*true' "$CFG" 2>/dev/null || exit 0

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || exit 0
# shellcheck source=./_pyresolve.sh
. "$HOOK_DIR/_pyresolve.sh"
PY="$(hooks_resolve_python "$PROJ")" || PY=""
[ -n "$PY" ] || exit 0

HOOK_INPUT="$input" "$PY" - "$PROJ" <<'PY' || true
import json, os, re, sys

proj = sys.argv[1]
MAX_ENTRIES = 3
CAP = 600

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass


def load(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None


try:
    inp = json.loads(os.environ.get("HOOK_INPUT", ""))
except Exception:
    sys.exit(0)
if not isinstance(inp, dict) or inp.get("tool_name") not in ("Edit", "Write", "MultiEdit"):
    sys.exit(0)
ti = inp.get("tool_input")
target = ti.get("file_path") if isinstance(ti, dict) else None
if not isinstance(target, str) or not target.strip():
    sys.exit(0)

cfg = load(os.path.join(proj, ".claude", "project.json"))
if not isinstance(cfg, dict):
    sys.exit(0)
pipe = cfg.get("pipeline") if isinstance(cfg.get("pipeline"), dict) else {}
gcfg = pipe.get("gotchas") if isinstance(pipe.get("gotchas"), dict) else {}
if gcfg.get("inject") is not True:
    sys.exit(0)
gfile = cfg.get("gotchas_file")
if not isinstance(gfile, str) or not gfile.strip():
    gfile = "GOTCHAS.md"
gpath = gfile if os.path.isabs(gfile) else os.path.join(proj, gfile)


def norm(p):
    p = p.replace("\\", "/").strip()
    # MSYS spelling /c/x -> c:/x, so one root string matches both forms.
    m = re.match(r"^/([A-Za-z])/(.*)$", p)
    if m:
        p = m.group(1) + ":/" + m.group(2)
    return p


rel = norm(target)
root = norm(proj).rstrip("/")
if root and rel.lower().startswith(root.lower() + "/"):
    rel = rel[len(root) + 1:]
if rel.startswith("./"):
    rel = rel[2:]
if not rel or rel.startswith("../"):
    sys.exit(0)

try:
    with open(gpath, encoding="utf-8", errors="replace") as fh:
        text = fh.read().replace("\r\n", "\n").replace("\r", "\n")
except Exception:
    sys.exit(0)

# Entries: each `###` heading to the next `#`/`##`/`###` heading, fences respected.
entries, cur, fence = [], None, False
for line in text.split("\n"):
    if line.lstrip().startswith("```"):
        fence = not fence
    if not fence and re.match(r"^#{1,3}\s", line):
        if cur:
            entries.append(cur)
        cur = {"title": line.lstrip("#").strip(), "body": []} if line.startswith("### ") else None
        continue
    if cur is not None:
        cur["body"].append(line)
if cur:
    entries.append(cur)


def glob_re(g):
    g = norm(g).strip("`").strip()
    anchored = "/" in g.strip("/")
    g = g.lstrip("/")
    out, i = "", 0
    while i < len(g):
        c = g[i]
        if g.startswith("**/", i):
            out += "(?:.*/)?"
            i += 3
            continue
        if g.startswith("**", i):
            out += ".*"
            i += 2
            continue
        out += "[^/]*" if c == "*" else "[^/]" if c == "?" else re.escape(c)
        i += 1
    if g.endswith("/"):
        out += ".*"
    return re.compile(("^" if anchored else "^(?:.*/)?") + out + "$", re.I)


def matches_paths(globs):
    for g in globs:
        try:
            if glob_re(g).match(rel):
                return True
        except re.error:
            continue
    return False


def matches_backticks(body):
    base = rel.rsplit("/", 1)[-1].lower()
    low = rel.lower()
    for tok in re.findall(r"`([^`\n]+)`", body):
        t = norm(tok).strip().rstrip("/")
        if t.startswith("./"):
            t = t[2:]
        if not t or t.startswith("../") or re.search(r"[\s*?<>|=(){}$]", t):
            continue
        tl = t.lower()
        if "/" in t:
            if low == tl or low.startswith(tl + "/"):
                return True
        elif re.search(r"\.[A-Za-z0-9]{1,6}$", t) and base == tl:
            return True
    return False


hits = []
for e in entries:
    body = "\n".join(e["body"])
    pm = re.search(r"^\*\*Paths\*\*:[ \t]*(.*)$", body, re.M)
    if pm:
        globs = [g.strip().strip("`").strip() for g in pm.group(1).split(",")]
        ok = matches_paths([g for g in globs if g])
    else:
        ok = matches_backticks(body)
    if ok:
        hits.append(e)
if not hits:
    sys.exit(0)

sid = str(inp.get("session_id") or "").replace("\r", "").replace("\n", "").strip()
seen_file = os.path.join(proj, ".claude", ".gotcha-seen")
seen = set()
try:
    with open(seen_file, encoding="utf-8") as fh:
        lines = fh.read().replace("\r", "").split("\n")
    if lines and lines[0] == sid:
        seen = {ln for ln in lines[1:] if ln}
except Exception:
    pass

fresh = [e for e in hits if e["title"] not in seen][:MAX_ENTRIES]
if not fresh:
    sys.exit(0)


def summary(e):
    body = e["body"]
    for idx, ln in enumerate(body):
        m = re.match(r"^\*\*Fix\*\*:[ \t]*(.*)$", ln)
        if m:
            parts = [m.group(1).strip()]
            for nxt in body[idx + 1:]:
                if not nxt.strip() or re.match(r"^\*\*[A-Za-z]+\*\*:", nxt):
                    break
                parts.append(nxt.strip())
            return "Fix: " + " ".join(p for p in parts if p)[:CAP]
    flat = " ".join(ln.strip() for ln in body if ln.strip())
    return flat[:CAP]


out = [f"[brainstorm-toolkit gotchas] known pitfalls for {rel}:"]
for e in fresh:
    out.append(f"- {e['title']}: {summary(e)}")
try:
    os.makedirs(os.path.dirname(seen_file), exist_ok=True)
    tmp = seen_file + ".tmp"
    keep = sorted(seen | {e["title"] for e in fresh})
    with open(tmp, "w", encoding="utf-8", newline="") as fh:
        fh.write("\n".join([sid] + keep) + "\n")
    os.replace(tmp, seen_file)
except Exception:
    pass
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "PreToolUse", "additionalContext": "\n".join(out)}}, ensure_ascii=False))
PY
exit 0
