#!/usr/bin/env bash
# brainstorm-toolkit — the one entry cron runs for the orchestrator tick, with an off switch.
#
# WHY THIS EXISTS: an unattended loop needs a way to stop it that does not mean hunting for a
# crontab line, a lock that keeps two ticks from overlapping, and a place where a failure of
# the loop's own machinery reaches the operator instead of dying in a cron log. The model tick
# itself is unchanged: this script runs `runner.sh start tick-<time>` in the foreground, so the
# lock spans it.
#
# Before the model tick it runs `lanes.sh sweep-locks` (stale git index.lock files), unless
# pipeline.loop.lock_reaper is false, and `pick --dry-run --json`; after the tick it appends one
# line to <state>/pick-shadow.log comparing what the picker would have started with the lanes
# the model moved to RUNNING. A picker failure is logged there and never stops the tick.
#
# The STOP file (pipeline.loop.stop_file, default <state>/STOP) is checked before anything
# else: no lock, no model, no runner. Runners already running finish and wait; a landing
# already past its gate finishes.
#
# State is <state>/ = $PARALLEL_STATE_DIR, else <main worktree>/.claude/parallel/: tick.log
# (one line per run), tick.enabled (written only by `run`: the opt-in that lets kicks start a tick), tick.lock.d (a mkdir lock holding the pid: flock is absent on stock
# macOS), tick-kicks (this UTC hour's kick count), tick-paused-hour (the hour a `paused` line
# was last logged). $TICK_HOUR overrides the UTC hour key (tests only).
#
# A run that fails in this script's own steps adds one HUMAN.md item (`tick failed: <step>
# exit <rc>`, source tick). A model tick that exits non-zero is only logged: 3 is permission
# denials, which the tick's own prompt already reports.
#
# Usage:
#   tick.sh pause [--reason R] [--all]   write the STOP file (by, at, reason, all)
#   tick.sh resume                       remove the STOP file and log who resumed
#   tick.sh status [--json]              PAUSED line first when stopped, then the last tick
#                                        log line, the orchestrator lease holder and the
#                                        count of runners in flight
#   tick.sh run                          one tick: STOP check, lock, lock sweep, then the model tick
#   tick.sh kick                         run behind a per-hour counter (a lane or fix-round
#                                        exit calls this); pipeline.loop.kicks_per_hour, 0 = off
#   tick.sh cron-lines                   print the hourly crontab line for this repo; installs
#                                        nothing
#   tick.sh pick --dry-run [--json]      which QUEUED rows of <state>/queue.md would start now and
#                                        why the others would not; starts nothing, changes
#                                        nothing, runs no model (without --dry-run: exit 2)
#   tick.sh queue-columns                add the p, starts, serial and needs columns to the end
#                                        of every queue table that lacks them; safe to repeat
#
# Exit codes: 0 ok (a paused, busy or skipped run is ok), 1 pick or queue-columns could not read
# its inputs, 2 usage.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { sed -n '/^# Usage:$/,/^# Exit codes/{/^# Exit codes/d;/^#/p;}' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[ $# -ge 1 ] || usage
SUB="$1"; shift

PY="$(bash "$HERE/py.sh" --print 2>/dev/null)" || true
[ -n "$PY" ] || { echo "tick.sh: no working python interpreter (see scripts/py.sh)" >&2; exit 1; }
export PYTHONIOENCODING=utf-8 PYTHONUTF8=1

if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then PROJ="$CLAUDE_PROJECT_DIR"
elif common="$(git rev-parse --git-common-dir 2>/dev/null)"; then PROJ="$(cd "$(dirname "$common")" && pwd)"
else PROJ="$PWD"; fi
if [ -n "${PARALLEL_STATE_DIR:-}" ]; then STATE="$PARALLEL_STATE_DIR"; else STATE="$PROJ/.claude/parallel"; fi
# Child scripts must agree on the project; cron sets no CLAUDE_PROJECT_DIR.
export CLAUDE_PROJECT_DIR="$PROJ"
LOG="$STATE/tick.log"
LOCK="$STATE/tick.lock.d"

REASON=""; ALL="no"; JSON=0; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --reason) REASON="${2:-}"; shift 2 ;;
    --all)    ALL="yes"; shift ;;
    --json)   JSON=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage ;;
    *) echo "tick.sh: unknown argument $1" >&2; usage ;;
  esac
done

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
hour_key() { if [ -n "${TICK_HOUR:-}" ]; then printf '%s' "$TICK_HOUR"; else date -u +%Y%m%d%H; fi; }
log() { mkdir -p "$STATE"; printf '%s tick %s\n' "$(now_utc)" "$*" >> "$LOG"; }

# <dotted.key> [default]: a value from .claude/project.json, else the default.
cfg() {
  "$PY" - "$PROJ/.claude/project.json" "$1" "${2:-}" <<'PYEOF' | tr -d '\r'
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))
    for k in sys.argv[2].split("."):
        v = v[k]
except Exception:
    v = None
if isinstance(v, list):
    v = ",".join(str(x) for x in v)
elif v is True:
    v = "1"
print(sys.argv[3] if v is None or v is False or v == "" or isinstance(v, dict) else v)
PYEOF
}

# `on` unless pipeline.loop.lock_reaper is literally false (cfg cannot tell false from unset).
lock_reaper_state() {
  "$PY" - "$PROJ/.claude/project.json" <<'PYEOF' | tr -d '\r'
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))["pipeline"]["loop"]["lock_reaper"]
except Exception:
    v = None
print("off" if v is False else "on")
PYEOF
}

abs_path() { case "$1" in /*|[A-Za-z]:*) printf '%s' "$1" ;; *) printf '%s/%s' "$PROJ" "$1" ;; esac; }
stop_file() { local v; v="$(cfg pipeline.loop.stop_file)"; if [ -n "$v" ]; then abs_path "$v"; else printf '%s/STOP' "$STATE"; fi; }
stop_field() { tr -d '\r' < "$1" | sed -n "s/^$2: *//p" | head -n 1; }
who_am_i() { printf '%s' "${USER:-${USERNAME:-$(whoami 2>/dev/null || echo unknown)}}"; }

# <mode> args...: the queue.md reader behind pick, queue-columns and the shadow log.
# Modes: pick QUEUE BRIEFS CAP OPEN_JSON LANES_TEXT json|text; columns QUEUE; running QUEUE;
# shadow QUEUE BEFORE_CSV PICK_JSON PICK_RC.
pyq() {
  "$PY" - "$@" <<'PYEOF' | tr -d '\r'
import datetime, fnmatch, json, os, re, sys

NEW_COLS = ("p", "starts", "serial", "needs")
LIVE_STATES = ("RUNNING", "IN REVIEW", "FIX-", "ACCEPTED", "LANDING")


def cells_of(line):
    s = line.strip()[1:]
    if s.endswith("|"):
        s = s[:-1]
    return [c.strip().strip("`").strip() for c in s.split("|")]


def read_text(path):
    with open(path, encoding="utf-8-sig", newline="") as f:
        return f.read().replace("\r", "")


def tables(text):
    """Every markdown table whose header names `lane` and `state`: (header, [row dict])."""
    out, block = [], []
    for ln in text.split("\n") + [""]:
        if ln.strip().startswith("|"):
            block.append(ln)
            continue
        if block:
            head = [c.lower() for c in cells_of(block[0])]
            if "lane" in head and "state" in head:
                rows = []
                for b in block[1:]:
                    c = cells_of(b)
                    if all(set(x) <= set("-: ") for x in c):
                        continue
                    rows.append({h: (c[i] if i < len(c) else "") for i, h in enumerate(head)})
                out.append((head, rows))
            block = []
    return out


def read_rows(path):
    if not os.path.isfile(path):
        return []
    rows = []
    for head, trs in tables(read_text(path)):
        for r in trs:
            r["_cols"] = all(c in head for c in NEW_COLS)
            r["_i"] = len(rows)
            r["lane"] = re.sub(r"^lane/", "", r.get("lane", ""))
            rows.append(r)
    return rows


def is_live(state):
    return state.upper().startswith(LIVE_STATES)


def owned_globs(path):
    """The glob on each `- ` line of the brief's `## You own` section: the first backticked
    span, else the first word. None when the brief file is missing."""
    if not os.path.isfile(path):
        return None
    out, on = [], False
    for ln in read_text(path).split("\n"):
        if re.match(r"^##\s", ln):
            on = bool(re.match(r"^##\s+You own\b", ln, re.I))
            continue
        m = re.match(r"^\s*-\s+(.*\S)", ln) if on else None
        if not m:
            continue
        t = m.group(1)
        b = re.match(r"`([^`]+)`", t)
        tok = b.group(1) if b else t.split()[0]
        tok = tok.strip().strip("`,;")
        if tok and not tok.startswith("<"):
            out.append(tok)
    return out


def norm(g):
    g = g.replace("\\", "/")
    while g.startswith("./"):
        g = g[2:]
    return g


def overlap(a, b):
    a, b = norm(a), norm(b)
    wa, wb = re.search(r"[*?\[]", a), re.search(r"[*?\[]", b)
    if not wa and not wb:
        return a == b or a.startswith(b.rstrip("/") + "/") or b.startswith(a.rstrip("/") + "/")
    if fnmatch.fnmatchcase(a, b) or fnmatch.fnmatchcase(b, a):
        return True
    pa, pb = a[:wa.start()] if wa else a, b[:wb.start()] if wb else b
    return pa.startswith(pb) or pb.startswith(pa)


NAME = re.compile(r"^[A-Za-z0-9._-]+$")


def parse_time(s):
    s = re.sub(r"Z$", "", s.strip()).replace("T", " ")
    for f in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return datetime.datetime.strptime(s, f).replace(tzinfo=datetime.timezone.utc)
        except ValueError:
            pass
    return None


def parse_starts(cell):
    c = cell.strip()
    low = c.lower()
    if low in ("now", "attended"):
        return (low, None)
    if low.startswith("after:"):
        ids = [x.strip() for x in c[6:].split(",")]
        if ids and all(NAME.match(x) for x in ids):
            return ("after", ids)
        return None
    if low.startswith("not-before:"):
        t = parse_time(c[11:])
        return ("not-before", t) if t else None
    return None


def parse_needs(cell):
    c = cell.strip()
    if not c:
        return []
    ids = [x.strip().upper() for x in c.split(",")]
    return ids if all(re.match(r"^Q\d+$", x) for x in ids) else None


def pick(queue, briefs, cap, open_json, lanes_text, as_json):
    open_ids = [e["id"].upper() for e in json.loads(open_json or "{}").get("open", [])]
    rows = read_rows(queue)
    by_lane = {}
    for r in rows:
        by_lane.setdefault(r["lane"], r)
    live = []
    for r in rows:
        if is_live(r["state"]) and r["lane"] not in live:
            live.append(r["lane"])
    for ln in lanes_text.split("\n"):
        n = ln.split("\t")[0].strip()
        if n and n not in by_lane and n not in live:
            live.append(n)
    now = datetime.datetime.now(datetime.timezone.utc)
    owned = {}

    def globs(lane):
        if lane not in owned:
            owned[lane] = owned_globs(os.path.join(briefs, lane + ".md"))
        return owned[lane]

    def serial_of(lane):
        return by_lane[lane].get("serial", "").strip() if lane in by_lane else ""

    def done(lane):
        return lane in by_lane and by_lane[lane]["state"].upper().startswith("DONE")

    cands = [r for r in rows if r["state"].upper().startswith("QUEUED")]

    def pkey(r):
        try:
            return (int(r.get("p", "").strip()), r["_i"])
        except ValueError:
            return (10 ** 9, r["_i"])

    started, skipped = [], []
    for r in sorted(cands, key=pkey):
        lane = r["lane"]
        p, starts_cell = r.get("p", "").strip(), r.get("starts", "")
        st, needs = parse_starts(starts_cell), parse_needs(r.get("needs", ""))
        serial = r.get("serial", "").strip()
        reason = None
        if (not r["_cols"] or not NAME.match(lane) or st is None or needs is None
                or (p and not re.match(r"^-?\d+$", p)) or (serial and not NAME.match(serial))):
            reason = "unparsed"
        else:
            kind, val = st
            open_need = [x for x in needs if x in open_ids]
            mine = globs(lane)
            clash = None
            if mine:
                clash = next((o for o in live + started
                              if any(overlap(a, b) for a in mine for b in (globs(o) or []))), None)
            if (kind == "attended" or (kind == "after" and not all(done(x) for x in val))
                    or (kind == "not-before" and val > now)):
                reason = "waiting:" + starts_cell.strip()
            elif open_need:
                reason = "needs:" + open_need[0]
            elif mine is None:
                reason = "no-brief"
            elif not mine:
                reason = "no-owned-paths"
            elif clash:
                reason = "overlap:" + clash
            elif len(live) + len(started) >= cap:
                reason = "cap"
            elif serial and any(serial_of(o) == serial for o in live + started):
                reason = "serial:" + serial
        if reason:
            skipped.append({"lane": lane, "reason": reason})
        else:
            started.append(lane)
    if as_json == "json":
        print(json.dumps({"started": started, "skipped": skipped, "live": live, "cap": cap},
                         ensure_ascii=False))
    else:
        print("would start: " + (", ".join(started) or "none"))
        for s in skipped:
            print("skip %s: %s" % (s["lane"], s["reason"]))
        print("live: %s (cap %d)" % (", ".join(live) or "none", cap))


def columns(queue):
    if not os.path.isfile(queue):
        print("tick.sh queue-columns: no queue file at %s" % queue, file=sys.stderr)
        return 1
    with open(queue, encoding="utf-8", newline="") as f:
        text = f.read()
    out, block, added = [], [], set()

    def flush():
        head = [c.lower() for c in cells_of(block[0].rstrip("\r"))]
        if "lane" not in head or "state" not in head:
            out.extend(block)
            return
        miss = [c for c in NEW_COLS if c not in head]
        added.update(miss)
        for i, ln in enumerate(block):
            cr = "\r" if ln.endswith("\r") else ""
            b = (ln[:-1] if cr else ln).rstrip()
            if not b.endswith("|"):
                b += " |"
            if i == 0:
                b += "".join(" %s |" % c for c in miss)
            elif i == 1 and all(set(x) <= set("-: ") for x in cells_of(b)):
                b += "".join(" --- |" for _ in miss)
            else:
                b += "".join("  |" for _ in miss)
            out.append(b + cr)

    for ln in text.split("\n"):
        if ln.strip().startswith("|"):
            block.append(ln)
            continue
        if block:
            flush()
            block = []
        out.append(ln)
    if block:
        flush()
    if not added:
        print("unchanged")
        return 0
    tmp = "%s.tmp%d" % (queue, os.getpid())
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        f.write("\n".join(out))
    os.replace(tmp, queue)
    print("added: " + ",".join(c for c in NEW_COLS if c in added))
    return 0


def running(queue):
    return [r["lane"] for r in read_rows(queue) if r["state"].upper().startswith("RUNNING")]


def shadow(queue, before_csv, pick_json, pick_rc):
    before = set(x for x in before_csv.split(",") if x)
    try:
        moved = [x for x in running(queue) if x not in before]
    except Exception:
        moved = []
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        would, err = json.loads(pick_json)["started"], ""
    except Exception:
        would, err = [], " pick-error=rc%s" % pick_rc
    agree = "yes" if not err and sorted(would) == sorted(moved) else "no"
    print("%s would-start=%s moved=%s agree=%s%s" % (
        now, ",".join(would) or "-", ",".join(moved) or "-", agree, err))


a = sys.argv[1:]
mode = a[0]
if mode == "pick":
    try:
        cap = int(a[3])
    except ValueError:
        cap = 2
    pick(a[1], a[2], cap, a[4], a[5], a[6])
elif mode == "columns":
    sys.exit(columns(a[1]))
elif mode == "running":
    print(",".join(running(a[1])))
elif mode == "shadow":
    shadow(a[1], a[2], a[3], a[4])
PYEOF
}

# pick_cmd json|text: the picker's answer for the current queue, without side effects.
pick_cmd() {
  local open lanes cap
  open="$(bash "$HERE/human-questions.sh" list --json --file "$PROJ/HUMAN.md" | tr -d '\r')" \
    || { echo "tick.sh pick: cannot read the open questions (human-questions.sh list failed)" >&2; return 1; }
  lanes="$(cd "$PROJ" && bash "$HERE/lanes.sh" list | tr -d '\r')" \
    || { echo "tick.sh pick: cannot list the lanes (lanes.sh list failed)" >&2; return 1; }
  cap="$(cfg pipeline.parallel.max_writers 2)"
  case "$cap" in ''|*[!0-9]*) cap=2 ;; esac
  pyq pick "$STATE/queue.md" "$STATE/briefs" "$cap" "$open" "$lanes" "$1"
}

case "$SUB" in
  pick)
    if [ "$DRY" -ne 1 ]; then echo "tick.sh pick: only --dry-run is available; this release never starts a lane from the picker" >&2; exit 2; fi
    if [ "$JSON" -eq 1 ]; then pick_cmd json; else pick_cmd text; fi
    exit $? ;;

  queue-columns)
    pyq columns "$STATE/queue.md"
    exit $? ;;

  pause)
    SF="$(stop_file)"
    mkdir -p "$(dirname "$SF")" "$STATE"
    printf 'by: %s\nat: %s\nreason: %s\nall: %s\n' "$(who_am_i)" "$(now_utc)" "${REASON:-none given}" "$ALL" > "$SF"
    log "pause by=$(who_am_i) all=$ALL reason=${REASON:-none given}"
    echo "paused: $SF"
    exit 0 ;;

  resume)
    SF="$(stop_file)"
    if [ -f "$SF" ]; then
      rm -f "$SF"
      log "resume by=$(who_am_i)"
      echo "resumed"
    else
      echo "not paused"
    fi
    exit 0 ;;

  status)
    SF="$(stop_file)"
    P_AT=""; P_BY=""; P_WHY=""; P_ALL=""
    if [ -f "$SF" ]; then
      P_AT="$(stop_field "$SF" at)"; P_BY="$(stop_field "$SF" by)"
      P_WHY="$(stop_field "$SF" reason)"; P_ALL="$(stop_field "$SF" all)"
    fi
    LAST=""; [ ! -f "$LOG" ] || LAST="$(tail -n 1 "$LOG" | tr -d '\r')"
    HOLDER="$(bash "$HERE/lease.sh" list 2>/dev/null | tr -d '\r' | awk -F'\t' '$1 == "orchestrator" {print $2; exit}' || true)"
    LIVE=0
    for d in "$STATE"/runners/*/; do
      [ -f "${d}last-prompt.md" ] && [ ! -f "${d}verdict.json" ] && LIVE=$((LIVE + 1))
    done
    if [ "$JSON" -eq 1 ]; then
      "$PY" - "${P_AT:-}" "$P_BY" "$P_WHY" "$P_ALL" "$([ -f "$SF" ] && echo 1 || echo 0)" "$LAST" "$HOLDER" "$LIVE" <<'PYEOF'
import json, sys
a = sys.argv
print(json.dumps({"paused": a[5] == "1", "since": a[1], "by": a[2], "reason": a[3], "all": a[4] == "yes",
                  "last_tick": a[6], "orchestrator": a[7], "runners_live": int(a[8])}))
PYEOF
    else
      [ ! -f "$SF" ] || echo "PAUSED since $P_AT by $P_BY: $P_WHY"
      echo "last tick: ${LAST:-none}"
      echo "orchestrator lease: ${HOLDER:-free}"
      echo "runners in flight: $LIVE"
    fi
    exit 0 ;;

  cron-lines)
    script="scripts/tick.sh"
    [ -f "$PROJ/$script" ] && [ "$HERE" = "$PROJ/scripts" ] && script="$PROJ/$script" || script="$HERE/tick.sh"
    printf '0 * * * * cd "%s" && bash "%s" run >> .claude/parallel/tick.log 2>&1\n' "$PROJ" "$script"
    exit 0 ;;

  run|kick) ;;
  *) echo "tick.sh: unknown subcommand $SUB" >&2; usage ;;
esac

# ── run and kick ────────────────────────────────────────────────────────────────────────
# A kick is a run behind guards. Each guard is cheap and a kick skips quietly: a lane that
# exits while a tick is running must not eat the hourly quota.
# Opt-in marker: only `tick.sh run` writes tick.enabled, so a kick in a repo whose cron never ran
# a tick (or that only ran `pause`) touches nothing, not even the log.
if [ "$SUB" = "kick" ] && [ ! -f "$STATE/tick.enabled" ]; then exit 0; fi
SF="$(stop_file)"
mkdir -p "$STATE"
if [ -f "$SF" ]; then
  H="$(hour_key)"
  if [ "$(cat "$STATE/tick-paused-hour" 2>/dev/null || true)" != "$H" ]; then
    printf '%s' "$H" > "$STATE/tick-paused-hour"
    log "paused: $(stop_field "$SF" reason)"
  fi
  exit 0
fi

PROMPT_REL="$(cfg pipeline.loop.tick_prompt .claude/tick.md)"
PROMPT_FILE="$(abs_path "$PROMPT_REL")"

if [ "$SUB" = "kick" ]; then
  [ -f "$PROMPT_FILE" ] || exit 0
fi

lock_alive() {
  local p
  p="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [ -n "$p" ]; then kill -0 "$p" 2>/dev/null; return; fi
  # No pid yet: the holder is between mkdir and its pid write unless the lock is old.
  [ -z "$(find "$LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ]
}

if [ "$SUB" = "kick" ]; then
  if [ -d "$LOCK" ] && lock_alive; then log "kick skipped: tick running"; exit 0; fi
  CAP="$(cfg pipeline.loop.kicks_per_hour 4)"
  case "$CAP" in ''|*[!0-9]*) CAP=4 ;; esac
  H="$(hour_key)"; N=0
  KF="$STATE/tick-kicks"
  if [ -f "$KF" ] && [ "$(awk '{print $1}' "$KF" | tr -d '\r')" = "$H" ]; then N="$(awk '{print $2}' "$KF" | tr -d '\r')"; fi
  case "$N" in ''|*[!0-9]*) N=0 ;; esac
  if [ "$N" -ge "$CAP" ]; then log "kick skipped: cap $CAP/h"; exit 0; fi
  printf '%s %s\n' "$H" "$((N + 1))" > "$KF.tmp$$" && mv -f "$KF.tmp$$" "$KF"
fi

STEP="start"
LOCKED=0
on_exit() {
  local rc=$?
  if [ "$LOCKED" -eq 1 ] && [ "$(cat "$LOCK/pid" 2>/dev/null || true)" = "$$" ]; then rm -rf "$LOCK"; fi
  case "$rc" in 0|129|130|143) exit "$rc" ;; esac
  log "failed: $STEP exit $rc"
  bash "$HERE/human-questions.sh" add --question "tick failed: $STEP exit $rc" \
    --context "tick.sh $SUB stopped in its own step; see $LOG" --source tick --file "$PROJ/HUMAN.md" >/dev/null 2>&1 || true
  exit "$rc"
}
trap on_exit EXIT
trap 'exit 143' TERM INT HUP

STEP="config"
MODEL="$(cfg pipeline.loop.tick_model sonnet)"
TURNS="$(cfg pipeline.loop.tick_max_turns 80)"
case "$TURNS" in ''|*[!0-9]*) TURNS=80 ;; esac
TOOLS="$(cfg pipeline.loop.tick_allowed_tools)"
[ -n "$TOOLS" ] || TOOLS="$(cfg pipeline.parallel.runner.allowed_tools)"
if [ ! -f "$PROMPT_FILE" ]; then log "not-configured: no tick prompt at $PROMPT_REL (bash scripts/loop-runner.sh init-tick writes one)"; exit 0; fi
if [ -z "$TOOLS" ]; then log "not-configured: neither pipeline.loop.tick_allowed_tools nor pipeline.parallel.runner.allowed_tools is set"; exit 0; fi

# A `run` that got past the STOP and not-configured checks opts the repo into kicks.
if [ "$SUB" = "run" ]; then : > "$STATE/tick.enabled"; fi

STEP="lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  if lock_alive; then log "busy: another tick holds the lock (pid $(cat "$LOCK/pid" 2>/dev/null || echo unknown))"; exit 0; fi
  # Reap by rename: of two runs that both see a dead holder only one mv succeeds, so neither
  # can delete the other's fresh lock.
  STALE="$LOCK.stale.$$"
  if ! mv "$LOCK" "$STALE" 2>/dev/null; then log "busy: lost the lock to another tick"; exit 0; fi
  if [ -n "$(cat "$STALE/pid" 2>/dev/null || true)" ] && kill -0 "$(cat "$STALE/pid" 2>/dev/null)" 2>/dev/null; then
    # The renamed lock turned out to be live after all: put it back if the name is free.
    mv "$STALE" "$LOCK" 2>/dev/null || rm -rf "$STALE"
    log "busy: another tick holds the lock"; exit 0
  fi
  log "reaped a dead holder's lock (pid $(cat "$STALE/pid" 2>/dev/null || echo unknown))"
  rm -rf "$STALE"
  if ! mkdir "$LOCK" 2>/dev/null; then log "busy: lost the lock to another tick"; exit 0; fi
fi
LOCKED=1
printf '%s\n' "$$" > "$LOCK/pid"

# Tests only: fail inside this script's own steps.
if [ "${TICK_FAIL_STEP:-}" != "" ]; then STEP="$TICK_FAIL_STEP"; exit 7; fi

# A lock a killed git left behind blocks every commit in its folder until someone deletes it.
# Best-effort: the model tick still runs when the sweep cannot.
STEP="sweep-locks"
if [ "$(lock_reaper_state)" = on ]; then
  while IFS= read -r line; do log "locks: $line"; done < <(cd "$PROJ" && bash "$HERE/lanes.sh" sweep-locks 2>&1 | tr -d '\r' || true)
fi

# Shadow: what the picker would start, written down before the model decides. Never fatal.
STEP="pick-shadow"
PICK_JSON=""; PICK_RC=0
BEFORE_RUNNING="$(pyq running "$STATE/queue.md" 2>/dev/null)" || BEFORE_RUNNING=""
PICK_JSON="$(pick_cmd json 2>"$STATE/pick-shadow.err$$")" || PICK_RC=$?
if [ "$PICK_RC" -ne 0 ]; then log "pick failed rc=$PICK_RC: $(head -n 1 "$STATE/pick-shadow.err$$" 2>/dev/null | tr -d '\r')"; fi
rm -f "$STATE/pick-shadow.err$$"

STEP="runner"
RNAME="tick-$(date -u +%Y%m%d%H%M%S)"
base="$RNAME"; i=1
while [ -e "$STATE/runners/$RNAME" ]; do i=$((i + 1)); RNAME="$base-$i"; done
mrc=0
bash "$HERE/runner.sh" start "$RNAME" --prompt-file "$PROMPT_FILE" --max-turns "$TURNS" \
  --model "$MODEL" --allowed-tools "$TOOLS" || mrc=$?
log "ran runner=$RNAME exit=$mrc"

STEP="pick-shadow"
SHADOW="$(pyq shadow "$STATE/queue.md" "$BEFORE_RUNNING" "$PICK_JSON" "$PICK_RC" 2>/dev/null)" || SHADOW="$(now_utc) shadow-error"
printf '%s\n' "$SHADOW" >> "$STATE/pick-shadow.log" || true
exit 0
