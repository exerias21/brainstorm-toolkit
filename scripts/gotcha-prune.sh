#!/usr/bin/env bash
# brainstorm-toolkit — move finished gotchas out of GOTCHAS.md into an archive.
#
# GOTCHAS.md is read on demand and by the gotcha-inject hook, so every entry that no
# longer applies costs tokens for nothing. Two things mark an entry as finished:
#
#   - a `**Status**: resolved` line, or
#   - a `**Paths**:` line whose globs ALL match no file in the project tree.
#
# Free-text paths in an entry's body are never used: live entries cite paths such as
# `C:\tmp` purely as examples, and treating those as live paths would archive them.
# An entry with no Status and no Paths line is never touched.
#
# Usage:
#   gotcha-prune.sh [--file GOTCHAS.md] [--root DIR] [--dry-run]
#
# The archive is `<stem>.archive.md` beside the file (GOTCHAS.archive.md), not under
# docs/, which a consumer repo does not have. Its top holds one `### Title` line per
# archived entry, so a search for a title still finds it. The archive is written first,
# then the source is rewritten through a temp file and a rename; a re-run is idempotent
# by title. Nothing is ever deleted. A missing or entry-less file is a no-op (exit 0).
set -eu

PY=""
for c in "${BRAINSTORM_PYTHON:-}" python3 python py; do
  [ -n "$c" ] || continue
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'pass' >/dev/null 2>&1; then PY="$c"; break; fi
done
if [ -z "$PY" ]; then
  echo "gotcha-prune: no working python interpreter found" >&2
  exit 1
fi

FILE="GOTCHAS.md"; ROOT=""; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --file)    FILE="$2"; shift 2 ;;
    --root)    ROOT="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$(dirname "$FILE")"

PYCORE="$(mktemp)"
trap 'rm -f "$PYCORE"' EXIT
cat > "$PYCORE" <<'PYEOF'
import io, os, re, sys

path, root, dry = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
MARK = "<!-- archive-index-end -->"

try:
    with io.open(path, encoding="utf-8") as f:
        text = f.read()
except OSError:
    print("gotcha-prune: no file, nothing to move")
    raise SystemExit(0)

lines = text.split("\n")
H3 = re.compile(r'^###\s+(.+?)\s*$')
ANY = re.compile(r'^#{1,3}\s')

starts = [i for i, ln in enumerate(lines) if H3.match(ln)]
if not starts:
    print("gotcha-prune: no entries")
    raise SystemExit(0)


def entry_end(i):
    for j in range(i + 1, len(lines)):
        if ANY.match(lines[j]):
            end = j
            break
    else:
        end = len(lines)
    while end > i + 1 and lines[end - 1].strip() in ("", "---"):
        end -= 1
    return end


def globs_of(chunk):
    for ln in chunk:
        m = re.match(r'^\*\*Paths\*\*:\s*(.*)$', ln.strip())
        if m:
            out = []
            for g in m.group(1).split(","):
                g = g.strip().strip("`").strip().replace("\\", "/")
                if g.startswith("./"):
                    g = g[2:]
                if g:
                    out.append(g)
            return out
    return None


def to_re(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**/", i):
            out += "(?:.*/)?"; i += 3
        elif g.startswith("**", i):
            out += ".*"; i += 2
        elif g[i] == "*":
            out += "[^/]*"; i += 1
        elif g[i] == "?":
            out += "[^/]"; i += 1
        else:
            out += re.escape(g[i]); i += 1
    return re.compile("^" + out + "$")


tree = None


def tree_paths():
    global tree
    if tree is None:
        tree = []
        skip = {".git", "node_modules", ".venv", "__pycache__"}
        for d, dirs, files in os.walk(root):
            dirs[:] = [x for x in dirs if x not in skip]
            rel = os.path.relpath(d, root).replace("\\", "/")
            rel = "" if rel == "." else rel + "/"
            tree.extend(rel + x for x in files)
    return tree


def matches_any(g):
    g = g.rstrip("/")
    rx = to_re(g if "/" in g else "**/" + g)
    for p in tree_paths():
        parts = p.split("/")
        for k in range(1, len(parts) + 1):
            if rx.match("/".join(parts[:k])):
                return True
    return False


moves = []
for i in starts:
    chunk = lines[i:entry_end(i)]
    title = H3.match(lines[i]).group(1).strip()
    resolved = any(re.match(r'^\*\*Status\*\*:\s*resolved\b', ln.strip(), re.I) for ln in chunk)
    gl = globs_of(chunk)
    dead = bool(gl) and not any(matches_any(g) for g in gl)
    if resolved or dead:
        moves.append((i, i + len(chunk), title, chunk))

if not moves:
    print("gotcha-prune: nothing to move")
    raise SystemExit(0)
if dry:
    for _, _, t, _ in moves:
        print(f"would archive: {t}")
    raise SystemExit(0)


def write_atomic(p, content):
    tmp = p + ".tmp"
    try:
        with io.open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(content)
        os.replace(tmp, p)
    except OSError as e:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        print(f"error: could not write {p}: {e}", file=sys.stderr)
        raise SystemExit(1)


stem, _ = os.path.splitext(path)
apath = stem + ".archive.md"
try:
    with io.open(apath, encoding="utf-8") as f:
        atext = f.read()
except OSError:
    atext = ""
body = atext.split(MARK, 1)[1] if MARK in atext else ""
have = {m.group(1).strip().lower() for m in re.finditer(r'^###\s+(.+?)\s*$', body, re.M)}
for _, _, t, chunk in moves:
    if t.lower() not in have:
        body = body.rstrip("\n") + "\n\n" + "\n".join(chunk).rstrip("\n") + "\n"
        have.add(t.lower())
index = "".join(f"### {m.group(1).strip()}\n" for m in re.finditer(r'^###\s+(.+?)\s*$', body, re.M))
head = ("# GOTCHAS archive\n\nEntries moved out of GOTCHAS.md by `gotcha-prune.sh` (resolved, or every "
        "`**Paths**:` glob matches nothing). One index line per entry, then the full entries.\n\n")
write_atomic(apath, head + index + MARK + "\n\n" + body.strip("\n") + "\n")

drop = set()
for a, b, _, _ in moves:
    drop.update(range(a, b))
    # also drop the blank gap that followed the entry, so no double blank is left behind
    if b < len(lines) and lines[b].strip() == "" and (a == 0 or lines[a - 1].strip() == ""):
        drop.add(b)
kept = [ln for j, ln in enumerate(lines) if j not in drop]
write_atomic(path, "\n".join(kept).rstrip("\n") + "\n")
print(f"pruned: {len(moves)} entries -> {apath}")
PYEOF

"$PY" "$PYCORE" "$FILE" "$ROOT" "$DRY"
