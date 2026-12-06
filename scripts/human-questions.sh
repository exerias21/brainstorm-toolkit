#!/usr/bin/env bash
# brainstorm-toolkit — the ONE place that writes to HUMAN.md, the open-question log.
#
# WHY THIS EXISTS: a question only the operator can answer gets lost. Asked in a
# dialog, the dialog sits for hours and hides tick messages; typed as text, it
# scrolls away; parked as a `_manual_` TASKS row, nobody is prompted to answer it.
# HUMAN.md holds OPEN questions only. An answer moves to DECISIONS.md through
# record-decision.sh and the entry leaves HUMAN.md, so the question advisor finds
# the answer next time instead of the operator being asked again.
#
# Markdown, not JSON, like TASKS.md and DECISIONS.md: the file is the contract and
# `list --json` is the view. Writes are atomic (temp + rename) under a mkdir lock
# beside the file, so concurrent `add` calls from lanes and ticks never lose an
# entry. Lines that are not `## Q<N>` entries (a hand-kept file) are left as they are.
#
# Subcommands:
#
#   human-questions.sh init [--file HUMAN.md]
#     Writes the header-only file when absent; an existing file is never touched.
#
#   human-questions.sh add --question Q [--recommend R] [--context C] [--source S] [--file HUMAN.md]
#     Idempotent on the question (BOM, NFKC, whitespace, casefold). Prints {id, added}.
#
#   human-questions.sh list [--json] [--file HUMAN.md]
#     Open entries only.
#
#   human-questions.sh answer --id QN --answer A [--why W] [--file HUMAN.md]
#     Records the answer in DECISIONS.md (beside the file) first, then removes the
#     entry. --answer yes|go records the entry's recommendation.
#
#   human-questions.sh close --id QN --reason R --source S [--file HUMAN.md]
#     Answered elsewhere: records a decision with the source as evidence, then removes it.
#
#   human-questions.sh due --hours N [--mark] [--stamp NAME] [--file HUMAN.md]
#     Sweep timing. Prints {due, open, oldest_hours}; due means entries are open, the
#     oldest is at least N hours old and the last sweep stamp
#     (.claude/parallel/human-sweep.stamp beside the file) is at least N hours old.
#     --mark writes the stamp. --stamp NAME ([a-z0-9-], default human-sweep) picks
#     .claude/parallel/NAME.stamp, so a separate nudge never delays the sweep.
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
  sed -n '16,38p' "$0" | sed 's/^# \{0,1\}//'
}

[ $# -ge 1 ] || { usage; exit 2; }
SUBCMD="$1"; shift

FILE="HUMAN.md"
QUESTION=""; RECOMMEND=""; CONTEXT=""; SOURCE=""; ID=""; ANSWER=""; WHY=""; REASON=""
HOURS="4"; MARK=0; JSON=0; STAMP="human-sweep"
while [ $# -gt 0 ]; do
  case "$1" in
    --file)      FILE="$2"; shift 2 ;;
    --question)  QUESTION="$2"; shift 2 ;;
    --recommend) RECOMMEND="$2"; shift 2 ;;
    --context)   CONTEXT="$2"; shift 2 ;;
    --source)    SOURCE="$2"; shift 2 ;;
    --id)        ID="$2"; shift 2 ;;
    --answer)    ANSWER="$2"; shift 2 ;;
    --why)       WHY="$2"; shift 2 ;;
    --reason)    REASON="$2"; shift 2 ;;
    --hours)     HOURS="$2"; shift 2 ;;
    --mark)      MARK=1; shift ;;
    --stamp)     STAMP="$2"; shift 2 ;;
    --json)      JSON=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

case "$SUBCMD" in
  init|add|list|answer|close|due) ;;
  *) usage; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PYCORE="$(mktemp)"
trap 'rm -f "$PYCORE"' EXIT
cat > "$PYCORE" <<'PYEOF'
import io, json, os, re, subprocess, sys, time, unicodedata
from datetime import datetime, timezone

sub, path, script_dir = sys.argv[1:4]
opt = json.loads(sys.argv[4])

try:
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
except Exception:
    pass

HEADER = """# HUMAN.md
<!-- next-id: 1 -->

Open questions only the operator can answer. One `## Q<N>` entry per question, newest last.

Written by `scripts/human-questions.sh` -- add through the script, not by hand. An
answer moves to DECISIONS.md and the entry leaves this file.
"""

ENTRY_RE = re.compile(r'^##\s+Q(?P<n>\d+)\s+[-—]+\s+(?P<q>.+?)\s*$')
NEXT_RE = re.compile(r'^<!--\s*next-id:\s*(\d+)\s*-->\s*$')
FIELD_RE = re.compile(r'^-\s+(asked|source|recommend|context):\s*(.*?)\s*$')


def norm(text):
    t = unicodedata.normalize("NFKC", str(text).lstrip("﻿"))
    return re.sub(r"\s+", " ", t, flags=re.UNICODE).strip().casefold()


def one_line(text):
    return re.sub(r"\s+", " ", str(text or ""), flags=re.UNICODE).strip()


def read(p):
    try:
        with io.open(p, encoding="utf-8", newline="") as f:
            t = f.read()
    except OSError:
        return ""
    return t.lstrip("﻿").replace("\r\n", "\n").replace("\r", "\n")


def write_atomic(p, content):
    tmp = p + ".tmp"
    try:
        d = os.path.dirname(os.path.abspath(p))
        os.makedirs(d, exist_ok=True)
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


class Lock:
    """mkdir lock beside the file; a lock older than 60s is treated as abandoned."""

    def __init__(self, p):
        self.d = p + ".lock"

    def __enter__(self):
        deadline = time.time() + 30
        while True:
            try:
                os.mkdir(self.d)
                return self
            except FileExistsError:
                try:
                    if time.time() - os.path.getmtime(self.d) > 60:
                        os.rmdir(self.d)
                        continue
                except OSError:
                    pass
                if time.time() > deadline:
                    print(f"error: could not lock {path}", file=sys.stderr)
                    raise SystemExit(1)
                time.sleep(0.05)
            except OSError as e:
                print(f"error: could not lock {path}: {e}", file=sys.stderr)
                raise SystemExit(1)

    def __exit__(self, *a):
        try:
            os.rmdir(self.d)
        except OSError:
            pass


def parse(text):
    """Entries with their line span; everything else in the file is ignored."""
    lines = text.split("\n")
    heads = [(i, ENTRY_RE.match(ln)) for i, ln in enumerate(lines)]
    heads = [(i, m) for i, m in heads if m]
    out = []
    for k, (i, m) in enumerate(heads):
        end = len(lines)
        for j in range(i + 1, len(lines)):
            if lines[j].startswith("## "):
                end = j
                break
        e = {"id": "Q" + m.group("n"), "n": int(m.group("n")), "question": m.group("q"),
             "asked": "", "source": "", "recommend": "", "context": "", "start": i, "end": end}
        for ln in lines[i + 1:end]:
            fm = FIELD_RE.match(ln)
            if fm:
                e[fm.group(1)] = fm.group(2)
        out.append(e)
    return lines, out


def public(e):
    return {k: e[k] for k in ("id", "question", "asked", "source", "recommend", "context")}


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(s):
    try:
        return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()
    except ValueError:
        return None


def decisions_file():
    return os.path.join(os.path.dirname(os.path.abspath(path)), "DECISIONS.md")


def record_decision(title, why, evidence):
    cmd = [os.environ.get("HQ_BASH") or "bash", script_dir.replace("\\", "/").rstrip("/") + "/record-decision.sh", "add",
           "--title", title, "--why", why, "--evidence", evidence, "--file", decisions_file()]
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out = r.stdout.decode("utf-8", "replace").strip()
    if r.returncode != 0:
        print("error: record-decision.sh failed: " + (r.stderr.decode("utf-8", "replace").strip() or out),
              file=sys.stderr)
        raise SystemExit(1)
    return "skipped" if out.startswith("skip:") else "recorded"


def remove_entry(entry):
    text = read(path)
    lines, entries = parse(text)
    cur = [e for e in entries if e["id"] == entry["id"]]
    if not cur:
        return
    e = cur[0]
    rest = lines[:e["start"]] + lines[e["end"]:]
    write_atomic(path, "\n".join(rest).rstrip("\n") + "\n")


def find(entries, qid):
    qid = qid.strip().upper()
    for e in entries:
        if e["id"] == qid:
            return e
    print(f"error: no open entry {qid}", file=sys.stderr)
    raise SystemExit(1)


def emit(obj):
    print(json.dumps(obj, ensure_ascii=False))


if sub == "init":
    if os.path.exists(path):
        print(f"exists: {path}")
    else:
        with Lock(path):
            if not os.path.exists(path):
                write_atomic(path, HEADER)
        print(f"created: {path}")
    raise SystemExit(0)

if sub == "list":
    lines, entries = parse(read(path))
    if opt["json"]:
        print(json.dumps({"schema": 1, "file": path, "open": [public(e) for e in entries]},
                         indent=2, ensure_ascii=False))
    else:
        for e in entries:
            rec = f" -> recommend: {e['recommend']}" if e["recommend"] else ""
            print(f"{e['id']}: {e['question']}{rec}")
    raise SystemExit(0)

if sub == "add":
    q = one_line(opt["question"])
    if not q:
        print("add requires --question", file=sys.stderr)
        raise SystemExit(2)
    with Lock(path):
        text = read(path)
        lines, entries = parse(text)
        key = norm(q)
        for e in entries:
            if norm(e["question"]) == key:
                emit({"id": e["id"], "added": False})
                raise SystemExit(0)
        floor = max([e["n"] for e in entries] + [0]) + 1
        counter = None
        for i, ln in enumerate(lines):
            nm = NEXT_RE.match(ln)
            if nm:
                counter = (i, int(nm.group(1)))
                break
        if counter is not None:
            nid = max(counter[1], floor)
        else:
            cited = [int(x) for x in re.findall(r"HUMAN\.md Q(\d+)", read(decisions_file()))]
            nid = max([floor] + [c + 1 for c in cited])
        block = [f"## Q{nid} — {q}", f"- asked: {now_iso()}"]
        for name in ("source", "recommend", "context"):
            v = one_line(opt[name])
            if v:
                block.append(f"- {name}: {v}")
        base = text if text.strip() else HEADER
        blines = base.split("\n")
        mark = f"<!-- next-id: {nid + 1} -->"
        for i, ln in enumerate(blines):
            if NEXT_RE.match(ln):
                blines[i] = mark
                break
        else:
            blines.insert(0, mark)
        write_atomic(path, "\n".join(blines).rstrip("\n") + "\n\n" + "\n".join(block) + "\n")
    emit({"id": f"Q{nid}", "added": True})
    raise SystemExit(0)

if sub in ("answer", "close"):
    if not opt["id"]:
        print(f"{sub} requires --id", file=sys.stderr)
        raise SystemExit(2)
    with Lock(path):
        lines, entries = parse(read(path))
        e = find(entries, opt["id"])
        today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
        if sub == "answer":
            ans = one_line(opt["answer"])
            if not ans:
                print("answer requires --answer", file=sys.stderr)
                raise SystemExit(2)
            if ans.lower() in ("yes", "go"):
                if not e["recommend"]:
                    print(f"error: {e['id']} has no recommendation to accept", file=sys.stderr)
                    raise SystemExit(1)
                ans = e["recommend"]
            why = ans + (" " + one_line(opt["why"]) if one_line(opt["why"]) else "")
            evidence = f"operator answer {today}, HUMAN.md {e['id']}"
        else:
            if not opt["reason"] or not opt["source"]:
                print("close requires --reason and --source", file=sys.stderr)
                raise SystemExit(2)
            why = one_line(opt["reason"])
            evidence = one_line(opt["source"])
        status = record_decision(e["question"], why, evidence)
        remove_entry(e)
    emit({"id": e["id"], "closed": True, "decision": status})
    raise SystemExit(0)

if sub == "due":
    try:
        hours = float(opt["hours"])
    except ValueError:
        print("due: --hours must be a number", file=sys.stderr)
        raise SystemExit(2)
    lines, entries = parse(read(path))
    now = time.time()
    ages = [(now - t) / 3600.0 for t in (parse_iso(e["asked"]) for e in entries) if t is not None]
    oldest = max(ages) if ages else 0.0
    sname = opt.get("stamp") or "human-sweep"
    if not re.fullmatch(r"[a-z0-9-]+", sname):
        print("due: --stamp must match [a-z0-9-]+", file=sys.stderr)
        raise SystemExit(2)
    stamp = os.path.join(os.path.dirname(os.path.abspath(path)), ".claude", "parallel", sname + ".stamp")
    last = None
    try:
        last = float(read(stamp).strip())
    except ValueError:
        last = None
    stamp_ok = last is None or (now - last) / 3600.0 >= hours
    due = bool(entries) and oldest >= hours and stamp_ok
    res = {"due": due, "open": len(entries), "oldest_hours": round(oldest, 2)}
    if opt["mark"]:
        write_atomic(stamp, f"{int(now)}\n")
        res["marked"] = True
    emit(res)
    raise SystemExit(0)
PYEOF

OPTS="$("$PY" -c 'import json,sys; k=["question","recommend","context","source","id","answer","why","reason","hours"]; d=dict(zip(k,sys.argv[1:10])); d["mark"]=sys.argv[10]=="1"; d["json"]=sys.argv[11]=="1"; d["stamp"]=sys.argv[12]; print(json.dumps(d))' \
  "$QUESTION" "$RECOMMEND" "$CONTEXT" "$SOURCE" "$ID" "$ANSWER" "$WHY" "$REASON" "$HOURS" "$MARK" "$JSON" "$STAMP")"

HQ_BASH="${BASH:-bash}"; export HQ_BASH
"$PY" "$PYCORE" "$SUBCMD" "$FILE" "$SCRIPT_DIR" "$OPTS"
