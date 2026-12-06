#!/usr/bin/env bash
# brainstorm-toolkit — the ONE place that writes a decision to DECISIONS.md.
#
# WHY THIS EXISTS: the envelope records WHAT happened (stages, verdicts, files),
# TASKS.md records WHAT IS LEFT, GOTCHAS.md records WHAT BIT US, AGENTS.md
# records HOW TO WORK HERE. Nothing records WHY WE CHOSE X OVER Y -- that lives
# only in the chat transcript and dies with the context window. A fresh session
# then re-litigates a settled call, or worse, quietly reverses it.
#
# WHY NOT A SESSION TRANSCRIPT: a transcript is the model grading its own
# homework. In the run this was built from, the model's own summaries were
# materially wrong four separate times ("61 tests green" when the suite was
# Windows-only and four tests structurally could not fail; "chmod 0600 applied"
# when it is a no-op on Windows; "it ran through the toolkit" when zero of nine
# stage templates were opened). Every one was caught by RUNNING something, never
# by re-reading a claim. A transcript would have preserved all four as facts and
# handed them to the next session with more authority than they earned. So this
# file records decisions with PROVENANCE -- a command, an exit code, a file:line,
# a measured number -- and refuses to be a narrative.
#
# Markdown, not JSON, for the same reason TASKS.md and GOTCHAS.md are markdown:
# the file is the contract, greppable and diffable, and a script emits the JSON
# view. `record-decision.sh json` is that view.
#
# Five subcommands:
#
#   record-decision.sh add --title T --why W [--rejected R] [--evidence E]
#                          [--slug S] [--file DECISIONS.md] [--dry-run]
#     Appends one block. Idempotent on --title: re-adding an existing title is a
#     no-op (exit 0), so a re-run of a stage cannot double-write.
#
#   record-decision.sh init [--file DECISIONS.md]
#     Writes the header-only file when it is absent. When it exists, prints "exists"
#     and changes nothing. Exit 0 both ways.
#
#   record-decision.sh json [--file DECISIONS.md]
#     Read-only. Emits {schema, decisions:[{date,title,slug,rejected,why,evidence}]}.
#     Never writes. Exit 0 even when the file is absent (decisions: []).
#
#   record-decision.sh harvest --plan PLAN.md [--slug S] [--file DECISIONS.md] [--dry-run]
#     Records each top-level bullet of the plan's "Alternatives Considered" section
#     as a decision (bold lead = title, the rest = why, rejected = "plan alternative").
#     Same title dedup as add. Reads the plan itself, so titles never pass through argv.
#     No plan file, or no such section: prints a note and exits 0.
#
#   record-decision.sh prune [--file DECISIONS.md] [--max 60] [--days 180] [--dry-run]
#     Moves entries beyond the newest --max, or older than --days by their heading
#     date, to <stem>.archive.md beside the file. Archive first, then the source is
#     rewritten; re-running is idempotent by title. Never deletes an entry.
set -eu

PY=""
for c in python3 python py; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'pass' >/dev/null 2>&1; then PY="$c"; break; fi
done
if [ -z "$PY" ]; then
  echo '{"error":"no working python interpreter found (tried python3, python, py)"}' >&2
  exit 1
fi

usage() {
  sed -n '25,49p' "$0" | sed 's/^# \{0,1\}//'
}

[ $# -ge 1 ] || { usage; exit 2; }
SUBCMD="$1"; shift

FILE="DECISIONS.md"
TITLE=""; WHY=""; REJECTED=""; EVIDENCE=""; SLUG=""; DRY_RUN=0; PLAN=""; MAXN=60; DAYS=180
while [ $# -gt 0 ]; do
  case "$1" in
    --file)     FILE="$2"; shift 2 ;;
    --title)    TITLE="$2"; shift 2 ;;
    --why)      WHY="$2"; shift 2 ;;
    --rejected) REJECTED="$2"; shift 2 ;;
    --evidence) EVIDENCE="$2"; shift 2 ;;
    --slug)     SLUG="$2"; shift 2 ;;
    --plan)     PLAN="$2"; shift 2 ;;
    --max)      MAXN="$2"; shift 2 ;;
    --days)     DAYS="$2"; shift 2 ;;
    --dry-run)  DRY_RUN=1; shift ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

PYCORE="$(mktemp)"
trap 'rm -f "$PYCORE"' EXIT
cat > "$PYCORE" <<'PYEOF'
import io, json, os, re, sys
from datetime import datetime, timezone

sub, path, title, why, rejected, evidence, slug, dry, plan, maxn, days = sys.argv[1:12]
dry = dry == "1"

HEADER = """# DECISIONS.md

Why things are the way they are. One block per decision, append-only, newest last.

Written by `scripts/record-decision.sh` -- do not hand-edit the structure; a
consumer parses it. Each block answers one question a future session would
otherwise re-litigate: what was chosen, what was rejected, and why.

**Record provenance, never a claim.** "122 tests pass (`python -m pytest tests/
-q`, exit 0)" is durable. "Phase 2 works" is a liability -- a self-report that a
later session will trust more than it deserves.
"""

BLOCK_RE = re.compile(
    r'^##\s+(?P<date>\d{4}-\d{2}-\d{2})\s+[-—]\s+(?P<title>.+?)\s*$', re.M)


def read(p):
    try:
        with io.open(p, encoding='utf-8') as f:
            return f.read()
    except OSError:
        return ""


def parse(text):
    out = []
    marks = list(BLOCK_RE.finditer(text))
    for i, m in enumerate(marks):
        body = text[m.end(): marks[i + 1].start() if i + 1 < len(marks) else len(text)]

        def field(name):
            fm = re.search(r'^-\s+\*\*' + name + r':\*\*\s*(.+?)\s*$', body, re.M)
            return fm.group(1).strip() if fm else None
        out.append({
            "date": m.group("date"),
            "title": m.group("title").strip(),
            "slug": field("slug"),
            "rejected": field("rejected"),
            "why": field("why"),
            "evidence": field("evidence"),
        })
    return out


text = read(path)

if sub == "json":
    print(json.dumps({"schema": 1, "file": path, "decisions": parse(text)}, indent=2))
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


if sub == "init":
    if os.path.exists(path):
        print(f"exists: {path}")
    else:
        write_atomic(path, HEADER)
        print(f"created: {path}")
    raise SystemExit(0)


def make_block(date, title, why, rejected, evidence, slug):
    lines = [f"\n## {date} — {title}\n"]
    if slug:
        lines.append(f"- **slug:** {slug}\n")
    if rejected:
        lines.append(f"- **rejected:** {rejected}\n")
    lines.append(f"- **why:** {why}\n")
    if evidence:
        lines.append(f"- **evidence:** {evidence}\n")
    return "".join(lines)


today = datetime.now(timezone.utc).strftime("%Y-%m-%d")

SECTION_RE = re.compile(r'^(#{1,6})\s+(?:Appendix:\s*)?Alternatives Considered\s*$', re.I)
BULLET_RE = re.compile(r'^[-*]\s+\*\*(.+?)\*\*\s*(.*)$')


def plan_alternatives(ptext):
    """(title, why) for each top-level bullet of the Alternatives Considered section."""
    lines = ptext.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    start = level = None
    for i, ln in enumerate(lines):
        m = SECTION_RE.match(ln)
        if m:
            start, level = i + 1, len(m.group(1))
            break
    if start is None:
        return None
    out, cur = [], None
    for ln in lines[start:]:
        h = re.match(r'^(#{1,6})\s', ln)
        if h and len(h.group(1)) <= level:
            break
        b = BULLET_RE.match(ln)
        if b:
            cur = [b.group(1).strip().rstrip(".:—- ").strip(), b.group(2).strip()]
            out.append(cur)
        elif cur is not None and ln.strip() and ln[:1] in " \t":
            cur[1] = (cur[1] + " " + ln.strip()).strip()
        elif not ln.strip():
            continue
        else:
            cur = None
    return [(t, w) for t, w in out if t]


if sub == "harvest":
    if not plan or not os.path.isfile(plan):
        print("harvest: no plan file, nothing to record")
        raise SystemExit(0)
    alts = plan_alternatives(read(plan))
    if not alts:
        print("harvest: plan has no Alternatives Considered bullets")
        raise SystemExit(0)
    known = {d["title"].lower() for d in parse(text)}
    added, skipped, blocks = [], [], []
    for t, w in alts:
        if t.lower() in known:
            skipped.append(t)
            continue
        known.add(t.lower())
        added.append(t)
        blocks.append(make_block(today, t, w or "not chosen (no reason given in the plan)",
                                 "plan alternative", "", slug))
    for t in skipped:
        print(f"skip: a decision titled {t!r} is already recorded")
    if dry:
        print("".join(blocks), end="")
        raise SystemExit(0)
    if blocks:
        write_atomic(path, (text if text.strip() else HEADER) + "".join(blocks))
    for t in added:
        print(f"recorded: {t}  -> {path}")
    print(f"harvest: {len(added)} recorded, {len(skipped)} already present")
    raise SystemExit(0)


ARCHIVE_MARK = "<!-- archive-index-end -->"


def archive_path(p):
    stem, _ = os.path.splitext(p)
    return stem + ".archive.md"


if sub == "prune":
    try:
        mx, dd = int(maxn), int(days)
    except ValueError:
        print("prune: --max and --days must be integers", file=sys.stderr)
        raise SystemExit(2)
    marks = list(BLOCK_RE.finditer(text))
    if not marks:
        print("prune: nothing to move")
        raise SystemExit(0)
    from datetime import timedelta
    cutoff = (datetime.now(timezone.utc) - timedelta(days=dd)).strftime("%Y-%m-%d")
    pre = text[:marks[0].start()]
    blocks = []
    for i, m in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
        raw = text[m.start():end]
        blocks.append((m.group("date"), m.group("title").strip(), raw.rstrip("\n") + "\n\n", i))
    newest = {b[3] for b in sorted(blocks, key=lambda b: (b[0], b[3]), reverse=True)[:mx]}
    move = [b for b in blocks if b[3] not in newest or b[0] < cutoff]
    if not move:
        print("prune: nothing to move")
        raise SystemExit(0)
    keep = [b for b in blocks if b not in move]
    if dry:
        for b in move:
            print(f"would archive: {b[0]} — {b[1]}")
        raise SystemExit(0)
    apath = archive_path(path)
    atext = read(apath)
    body = atext.split(ARCHIVE_MARK, 1)[1] if ARCHIVE_MARK in atext else ""
    have = {m.group("title").strip().lower() for m in BLOCK_RE.finditer(body)}
    for b in move:
        if b[1].lower() not in have:
            body = body.rstrip("\n") + "\n\n" + b[2].rstrip("\n") + "\n"
            have.add(b[1].lower())
    index = "".join(f"## {m.group('date')} — {m.group('title').strip()}\n" for m in BLOCK_RE.finditer(body))
    head = ("# DECISIONS archive\n\nEntries moved out of DECISIONS.md by `record-decision.sh prune`. "
            "One index line per entry (same heading shape, so a search for a title still finds it), "
            "then the full entries.\n\n")
    write_atomic(apath, head + index + ARCHIVE_MARK + "\n\n" + body.strip("\n") + "\n")
    write_atomic(path, (pre + "".join(b[2] for b in keep)).rstrip("\n") + "\n")
    print(f"pruned: {len(move)} entries -> {apath}")
    raise SystemExit(0)


# --- add ---
if not title or not why:
    print("add requires --title and --why", file=sys.stderr)
    raise SystemExit(2)

existing = parse(text)
if any(d["title"].lower() == title.lower() for d in existing):
    print(f"skip: a decision titled {title!r} is already recorded")
    raise SystemExit(0)

block = make_block(today, title, why, rejected, evidence, slug)

if dry:
    print(block, end="")
    raise SystemExit(0)

write_atomic(path, (text if text.strip() else HEADER) + block)
print(f"recorded: {title}  -> {path}")
PYEOF

case "$SUBCMD" in
  add|init|json|harvest|prune) ;;
  *) usage; exit 2 ;;
esac

"$PY" "$PYCORE" "$SUBCMD" "$FILE" "$TITLE" "$WHY" "$REJECTED" "$EVIDENCE" "$SLUG" "$DRY_RUN" "$PLAN" "$MAXN" "$DAYS"
