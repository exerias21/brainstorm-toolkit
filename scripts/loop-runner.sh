#!/usr/bin/env bash
# scripts/loop-runner.sh — fresh-process queue runner (OPT-IN, you run it yourself).
#
# Two modes. Both launch headless agents that edit files + run Bash unattended on the
# CURRENT repo — review the allowlist and understand the scope before using. Neither is a
# skill, a daemon, or wired by setup.sh. See docs/LOOP-HYGIENE.md.
#
# BATCH MODE (default). Processes the pending TASKS.md backlog in BATCHES so a long queue
# never bloats one session: each batch is a FRESH headless process (clean context) that
# runs sdlc in --queue mode over up to X items, then exits; the runner relaunches until the
# queue drains. Context resets every X items — at a clean completed-item boundary, never
# mid-plan. State is handed off via disk (.claude/pipeline/<slug>/run.json + .next-action
# + TASKS.md), which the toolkit already externalizes, so a cold process reads its
# position at startup and never `resume`s a prior transcript.
#
# Batch size X resolves:  --queue N  >  .claude/project.json pipeline.loop.batch_size
#                         >  pipeline.loop.max_items  >  5.  (5–10 is the useful range.)
# --fresh no  runs the WHOLE queue in ONE process (no context reset) — for short queues
#             where a reset isn't worth the per-process baseline re-pay.
# Batch mode makes NO git commits (sdlc hands off a validated tree).
#
# ITEM MODE (--lane), for cron. One run takes rows from TASKS.md one at a time: code, not a
# model, picks the row (close-tasks.sh next); each row gets its own lane
# (lanes.sh), its own fresh runner (runner.sh start) running /sdlc, and, when the run ends
# green, one commit made by the runner on its OWN lane branch only. merge-queue.sh then
# lands the lane (it alone moves the target ref; nothing here pushes). The run holds the
# `orchestrator` lease, so it stands aside for an interactive orchestrator, and ends with
# one loop.tick event. `cron-line` prints the crontab line for this repo; it installs
# nothing.
set -euo pipefail

PROJ="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$PROJ"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ENGINE="claude"          # claude | codex
FRESH="yes"              # yes = batch-handoff (fresh process per batch); no = one process
BATCH=""                 # X; empty -> project.json -> default
MODEL=""                 # optional model override (--model / -m)
DRY_RUN="0"
TASKS_FILE="TASKS.md"
PROJECT_JSON=".claude/project.json"
MODE="batch"             # batch | lane | cron-line | init-tick
MINUTE="17"

usage() {
  cat >&2 <<'USAGE'
usage: loop-runner.sh [--queue X] [--fresh yes|no] [--engine claude|codex] [--model M] [--dry-run]
       loop-runner.sh --lane [--queue X] [--dry-run]
       loop-runner.sh cron-line [--minute M]
       loop-runner.sh init-tick
  --queue X     items per fresh process (batch size). Default: project.json
                pipeline.loop.batch_size > pipeline.loop.max_items > 5.
  --fresh no    run the whole queue in ONE process (no context reset).
  --engine      claude (default) or codex.
  --model M     model override passed to the engine.
  --dry-run     print the batch-1 command and exit; run nothing.
  --lane        item mode: one lane, one fresh runner and one landing per TASKS.md row, up to
                --queue X rows (default pipeline.loop.max_items, else 5). For cron.
  cron-line     print a crontab line for this repo (never installs it); --minute M, default 17.
  init-tick     write .claude/tick.md (the orchestrator tick prompt) and .claude/parallel/queue.md
                (an empty queue table); refuses, writing nothing, when either already exists.
Extra engine flags: set LOOP_RUNNER_EXTRA (e.g. LOOP_RUNNER_EXTRA='--max-budget-usd 5').
USAGE
  exit 2
}

if [ "${1:-}" = "cron-line" ]; then MODE="cron-line"; shift; fi
if [ "${1:-}" = "init-tick" ]; then MODE="init-tick"; shift; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --queue)   BATCH="${2:-}"; shift 2 ;;
    --fresh)   FRESH="${2:-}"; shift 2 ;;
    --engine)  ENGINE="${2:-}"; shift 2 ;;
    --model)   MODEL="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN="1"; shift ;;
    --lane)    MODE="lane"; shift ;;
    --minute)  MINUTE="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
done

# ── init-tick: before any pre-flight or lease ───────────────────────────────────────────
if [ "$MODE" = "init-tick" ]; then
  [ $# -eq 0 ] || { echo "init-tick takes no arguments" >&2; usage; }
  TICK_REL="skills/orchestrate-parallel-agents/references/tick-prompt.md"
  tmpl=""
  for c in "$HERE/../$TICK_REL" "$PROJ/.claude/$TICK_REL" "$PROJ/.github/$TICK_REL" "$PROJ/.agents/$TICK_REL"; do
    if [ -f "$c" ]; then tmpl="$c"; break; fi
  done
  [ -n "$tmpl" ] || { echo "[loop-runner] init-tick: cannot find tick-prompt.md (looked beside the scripts and under the .claude, .github and .agents skills)" >&2; exit 1; }
  TICK_OUT="$PROJ/.claude/tick.md"
  QUEUE_OUT="$PROJ/.claude/parallel/queue.md"
  for f in "$TICK_OUT" "$QUEUE_OUT"; do
    if [ -e "$f" ]; then echo "[loop-runner] init-tick: $f already exists; nothing written. Delete it first to start over." >&2; exit 1; fi
  done
  table="$(awk '/^```queue[[:space:]]*$/{on=1; next} on && /^```/{exit} on{print}' "$tmpl" | tr -d '\r')"
  [ -n "$table" ] || { echo "[loop-runner] init-tick: no queue table block in $tmpl" >&2; exit 1; }
  mkdir -p "$PROJ/.claude/parallel"
  cp "$tmpl" "$TICK_OUT"
  printf '%s\n' "$table" > "$QUEUE_OUT"
  printf '[loop-runner] wrote %s and %s\n' "$TICK_OUT" "$QUEUE_OUT"
  exit 0
fi

# ── item mode and cron-line ─────────────────────────────────────────────────────────────
# The tools a runner needs for /sdlc: the lean default loads no Skill and no Agent, and
# --allowed-tools only approves a tool, it does not load it.
ITEM_TOOLS="Bash,Read,Edit,Write,Glob,Grep,Skill,Agent,TodoWrite"
ITEM_ALLOWED="Skill,Agent,Bash(git add:*),Bash(git commit:*),Bash(git restore:*)"
EM="$(printf '\xe2\x80\x94')"
HOLDER="loop-runner"

log() { printf '[loop-runner] %s\n' "$*"; }

# <dotted.key> [default]: a value from .claude/project.json, else the default.
cfg() {
  "$PY" - "$PROJECT_JSON" "$1" "${2:-}" <<'PYEOF' | tr -d '\r'
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))
    for k in sys.argv[2].split("."):
        v = v[k]
except Exception:
    v = None
if isinstance(v, list):
    v = ",".join(str(x) for x in v)
print(sys.argv[3] if v is None or v is False or v == "" or isinstance(v, dict) else v)
PYEOF
}

# `on` unless pipeline.loop.lock_reaper is literally false (cfg cannot tell false from unset).
lock_reaper_state() {
  "$PY" - "$PROJECT_JSON" <<'PYEOF' | tr -d '\r'
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))["pipeline"]["loop"]["lock_reaper"]
except Exception:
    v = None
print("off" if v is False else "on")
PYEOF
}

# <json> <key>: one top-level field of a JSON object, empty when absent.
jget() {
  printf '%s' "$1" | "$PY" -c 'import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
v = d.get(sys.argv[1], "")
print("" if v is None else v)' "$2" | tr -d '\r'
}

# Returns 0 when the runner allowlist is set and every entry can match; else prints why.
allowlist_problem() {
  local list out rc
  list="$(cfg pipeline.parallel.runner.allowed_tools)"
  if [ -z "$list" ]; then
    echo "pipeline.parallel.runner.allowed_tools is not set, so a headless runner has no commands it may run"
    return 1
  fi
  set +e; out="$(bash "$HERE/runner.sh" check-allowlist "$list,$ITEM_ALLOWED" 2>&1)"; rc=$?; set -e
  [ "$rc" -eq 0 ] && return 0
  printf 'an allowlist entry can never match: %s' "$(printf '%s' "$out" | grep '^  Bash(' | sed 's/^ *//' | tr '\n' ' ')"
  return 1
}

if [ "$MODE" = "cron-line" ] || [ "$MODE" = "lane" ]; then
  [ "$ENGINE" = "claude" ] || { echo "[loop-runner] item mode and cron-line need --engine claude" >&2; exit 2; }
  PY="$(bash "$HERE/py.sh" --print 2>/dev/null)" || true
  [ -n "$PY" ] || { echo "[loop-runner] no working python interpreter (see scripts/py.sh)" >&2; exit 1; }
  export PYTHONIOENCODING=utf-8 PYTHONUTF8=1
  # Child scripts must agree on the project; cron sets no CLAUDE_PROJECT_DIR.
  export CLAUDE_PROJECT_DIR="$PROJ"
fi

if [ "$MODE" = "cron-line" ]; then
  case "$MINUTE" in ''|*[!0-9]*) echo "--minute needs a number from 0 to 59" >&2; exit 2 ;; esac
  [ "$MINUTE" -le 59 ] || { echo "--minute needs a number from 0 to 59" >&2; exit 2; }
  if why="$(allowlist_problem)"; then :; else echo "[loop-runner] not printing a line: $why" >&2; exit 2; fi
  claude_bin="$(command -v claude 2>/dev/null || true)"
  case "$claude_bin" in
    /*|[A-Za-z]:*) ;;
    *) echo "[loop-runner] not printing a line: claude does not resolve to an absolute path (found: '${claude_bin:-nothing}')" >&2; exit 2 ;;
  esac
  if [ -z "$(cfg pipeline.parallel.gate_command)" ] && [ -z "$(cfg test.unit)" ]; then
    echo "[loop-runner] warning: pipeline.parallel.gate_command is unset, so merge-queue.sh will refuse every landing" >&2
  fi
  script="scripts/loop-runner.sh"
  [ -f "$PROJ/$script" ] && [ "$HERE" = "$PROJ/scripts" ] || script="$HERE/loop-runner.sh"
  printf '%s * * * * cd %s && PATH=%s:$PATH bash %s --lane >> .claude/parallel/loop-cron.log 2>&1\n' \
    "$MINUTE" "$PROJ" "$(dirname "$claude_bin")" "$script"
  exit 0
fi

if [ "$MODE" = "lane" ]; then
  STATE="${PARALLEL_STATE_DIR:-$PROJ/.claude/parallel}"
  FAILS="$STATE/loop-failures.tsv"
  QDIR="$STATE/loop-questions"
  LEASED=0
  LANDED_N=0; LANDED_TITLES=""; PARKED=0; QUESTIONS=0; ROWTEXT=""
  mkdir -p "$QDIR"

  [ -f "$TASKS_FILE" ] || { log "no $TASKS_FILE at repo root — nothing to run."; exit 0; }

  MAXI="$BATCH"
  [ -n "$MAXI" ] || MAXI="$(cfg pipeline.loop.max_items 5)"
  case "$MAXI" in ''|*[!0-9]*) echo "[loop-runner] max items must be a positive integer, got: '$MAXI'" >&2; exit 2 ;; esac
  [ "$MAXI" -ge 1 ] || { echo "[loop-runner] max items must be >= 1" >&2; exit 2; }
  MAXF="$(cfg pipeline.loop.max_row_failures 2)"
  case "$MAXF" in ''|*[!0-9]*|0) MAXF=2 ;; esac

  # A row only a human can fix, so the loop's problem reaches the operator's list.
  add_manual() {  # text unless-needle -> 0 when a row was added
    local out
    out="$(bash "$HERE/close-tasks.sh" add --file "$TASKS_FILE" --text "$1 $EM _manual_" --unless "$2" 2>&1 || true)"
    case "$out" in *'"added": true'*) return 0 ;; esac
    return 1
  }

  rc_why=""
  if rc_why="$(allowlist_problem)"; then :; else
    log "pre-flight failed: $rc_why"
    add_manual "Fix the runner allowlist for the unattended loop: $rc_why" "runner allowlist for the unattended loop" || true
    exit 2
  fi

  # The row to take next. A row that already failed in THIS run is fed to `next` as
  # failed past the limit, so a bad row is retried next run, not straight away.
  TRIED=""
  RUN_FAILS="$STATE/loop-failures.run.tsv"
  row_next() {
    local s
    {
      [ ! -f "$FAILS" ] || tr -d '\r' < "$FAILS"
      for s in $TRIED; do printf '%s\t9999\n' "$s"; done
    } > "$RUN_FAILS"
    bash "$HERE/close-tasks.sh" next --file "$TASKS_FILE" --failures "$RUN_FAILS" 2>/dev/null | tr -d '\r'
  }

  if [ "$DRY_RUN" = "1" ]; then
    log "dry-run: next row: $(row_next)"
    rm -f "$RUN_FAILS"
    exit 0
  fi

  fail_count() {
    local n
    n="$(awk -F'\t' -v s="$1" '{sub(/\r$/, "")} $1 == s {print $2; f = 1} END {if (!f) print 0}' "$FAILS" 2>/dev/null || true)"
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    echo "$n"
  }
  set_fail() {  # slug count; a count of 0 drops the row from the file
    local tmp="$FAILS.tmp$$"
    {
      [ ! -f "$FAILS" ] || tr -d '\r' < "$FAILS" | awk -F'\t' -v s="$1" '$1 != s'
      [ "$2" -le 0 ] || printf '%s\t%s\n' "$1" "$2"
    } > "$tmp"
    mv -f "$tmp" "$FAILS"
  }

  # Debris from an earlier run: landed loop-* lanes, and a git index.lock left by a
  # killed process (bdt lost landings to one); `lanes.sh sweep-locks` decides which locks are stale.
  sweep_debris() {
    local line name unl
    while IFS=$'\t' read -r name _ _ unl _; do
      case "$name" in loop-*) ;; *) continue ;; esac
      [ "$unl" = "unlanded=0" ] || continue
      if bash "$HERE/lanes.sh" remove "$name" >/dev/null 2>&1; then log "swept landed lane $name"; fi
    done < <(bash "$HERE/lanes.sh" list 2>/dev/null | tr -d '\r' || true)
    # pipeline.loop.lock_reaper false leaves every lock for a person.
    if [ "$(lock_reaper_state)" = on ]; then
      bash "$HERE/lanes.sh" sweep-locks 2>&1 | tr -d '\r' | while IFS= read -r line; do log "$line"; done || true
    fi
  }
  sweep_debris

  record_tick() {
    local lanes needs
    lanes="$(bash "$HERE/lanes.sh" list 2>/dev/null | tr -d '\r' | grep -c . || true)"
    needs="$(tr -d '\r' < "$TASKS_FILE" | grep -cE '^- \[[ ~]\] .*_manual_' || true)"
    bash "$HERE/runner.sh" tick --lanes-open "${lanes:-0}" --needs-operator "${needs:-0}" >/dev/null 2>&1 \
      || log "warning: could not record the loop.tick event"
  }

  on_exit() {
    local rc=$?
    rm -f "$RUN_FAILS"
    if [ "$LEASED" -eq 1 ]; then
      bash "$HERE/lease.sh" release orchestrator --holder "$HOLDER" >/dev/null 2>&1 || true
    fi
    exit "$rc"
  }
  trap on_exit EXIT
  trap 'exit 143' TERM INT HUP

  # A second cron run of this script would renew its own holder's lease and run alongside
  # the first, so a lease held by anyone, loop-runner included, means stand aside.
  held_by="$(bash "$HERE/lease.sh" list 2>/dev/null | tr -d '\r' | awk -F'\t' '$1 == "orchestrator" {print $2; exit}' || true)"
  if [ -z "$held_by" ] && ! bash "$HERE/lease.sh" acquire orchestrator --holder "$HOLDER" --ttl 7200 >/dev/null 2>&1; then
    held_by="another holder"
  fi
  if [ -n "$held_by" ]; then
    log "orchestrator lease held by $held_by; nothing to do this run."
    record_tick
    exit 0
  fi
  LEASED=1

  # The prompt's git rule is /sdlc's own, word for word: /sdlc and its sub-agents write no
  # git history; only the runner's final add and commit do.
  write_prompt() {  # file lane-path text questions-file
    {
      printf 'You run unattended in the git worktree %s (your current directory). Take exactly one task, then stop.\n\n' "$2"
      printf 'Task: %s\n\n' "$3"
      printf '1. Run /sdlc with that task as its input.\n\n'
      printf "GIT: never run a git command that writes — no stash, commit, checkout, switch, reset, restore, rebase, merge, clean, or branch creation. The working tree holds the user's uncommitted work; git that only reads (status, diff, log, show) is fine. If you need a clean baseline, report it as a blocker instead. This holds for /sdlc and every sub-agent it dispatches; only step 2 below may write.\n\n"
      printf '2. Only after /sdlc reports Stage 5 green, make the one commit this run is allowed, with exactly these commands in this order and nothing else that writes git state:\n'
      printf "   git restore -- TASKS.md        (only when TASKS.md is tracked here; the driver owns that file)\n"
      printf "   git add -A -- . ':!TASKS.md' ':!.claude'        (use git add --chmod=+x for a new executable, since core.filemode may be off)\n"
      printf '   git commit -m "<the suggested commit message from the hand-off>"\n\n'
      printf '3. If Stage 5 is not green, commit nothing: leave the tree as it is and say why in your final message.\n\n'
      printf '4. If you need an answer only the operator can give, do not guess and do not wait: write the question to %s and stop.\n\n' "$4"
      printf 'Never push, and never touch a git ref other than by that one commit.\n'
    } > "$1"
  }

  # A row the run could not finish: count it, put it back to open, and park it once it
  # has failed max_row_failures times.
  fail_item() {  # slug reason
    local n
    n=$(( $(fail_count "$1") + 1 ))
    set_fail "$1" "$n"
    TRIED="$TRIED $1"
    bash "$HERE/close-tasks.sh" mark --file "$TASKS_FILE" --row "$ROWTEXT" --state open >/dev/null 2>&1 || true
    log "$1 failed ($n of $MAXF): $2"
    if [ "$n" -ge "$MAXF" ]; then
      if bash "$HERE/close-tasks.sh" tag --file "$TASKS_FILE" --row "$ROWTEXT" --add manual --evidence "$2 ($n failed attempts)" >/dev/null 2>&1; then
        PARKED=$((PARKED + 1)); log "$1 parked as _manual_"
      else
        log "warning: could not tag $1 _manual_"
      fi
    fi
  }

  ATTEMPTS=0
  while [ "$ATTEMPTS" -lt "$MAXI" ]; do
    nxt="$(row_next)"
    ROWTEXT="$(jget "$nxt" text)"
    [ -n "$ROWTEXT" ] || { log "no row to take."; break; }
    slug="$(jget "$nxt" slug)"
    ATTEMPTS=$((ATTEMPTS + 1))
    log "row $slug: $ROWTEXT"

    if ! bash "$HERE/close-tasks.sh" mark --file "$TASKS_FILE" --row "$ROWTEXT" --state active >/dev/null 2>&1; then
      fail_item "$slug" "could not mark the row active in $TASKS_FILE"
      continue
    fi

    lane="loop-$slug-$(( $(fail_count "$slug") + 1 ))"
    ahead=0
    if git show-ref --verify --quiet "refs/heads/lane/$lane"; then
      ahead="$(git rev-list --count "HEAD..lane/$lane" 2>/dev/null || echo 0)"
      if [ "$ahead" -eq 0 ]; then bash "$HERE/lanes.sh" remove "$lane" --force >/dev/null 2>&1 || true; fi
    fi
    if [ "$ahead" -gt 0 ]; then
      # An earlier run left this lane committed but unlanded (the merge lease was busy).
      log "lane $lane already holds $ahead commit(s); retrying the landing"
    else
      if ! cout="$(bash "$HERE/lanes.sh" create "$lane" --no-task-row 2>&1)"; then
        fail_item "$slug" "lanes.sh create failed: $(printf '%s' "$cout" | tail -n 1 | cut -c1-120)"
        continue
      fi
      lpath="$(printf '%s' "$cout" | sed -n 's/.*path=//p' | tail -n 1 | tr -d '\r')"
      qfile="$QDIR/$slug.md"
      pfile="$STATE/loop-prompt-$lane.md"
      write_prompt "$pfile" "$lpath" "$ROWTEXT" "$qfile"
      log "starting runner $lane in $lpath"
      set +e
      bash "$HERE/runner.sh" start "$lane" --cwd "$lpath" --tools "$ITEM_TOOLS" --allowed-tools "+$ITEM_ALLOWED" --prompt-file "$pfile"
      rrc=$?
      set -e
      rm -f "$pfile"
      [ "$rrc" -eq 0 ] || log "runner $lane exited $rrc"
      ahead="$(git rev-list --count "HEAD..lane/$lane" 2>/dev/null || echo 0)"
    fi

    qfile="$QDIR/$slug.md"
    if [ -s "$qfile" ]; then
      q="$(tr -d '\r' < "$qfile" | awk 'NF {print; exit}' | cut -c1-160)"
      if add_manual "Question from the unattended loop: $q (full text in $qfile)" "loop-questions/$slug.md"; then
        QUESTIONS=$((QUESTIONS + 1)); log "question for the operator filed for $slug"
      fi
    fi

    if [ "$ahead" -eq 0 ]; then
      fail_item "$slug" "the run made no commit (/sdlc did not finish green)"
      bash "$HERE/lease.sh" renew orchestrator --holder "$HOLDER" --ttl 7200 >/dev/null 2>&1 || true
      continue
    fi

    vf="$STATE/loop-verdict-$$.json"
    rm -f "$vf"
    set +e
    lout="$(bash "$HERE/merge-queue.sh" land "lane/$lane" --no-task-row --verdict-file "$vf" 2>&1)"
    lrc=$?
    set -e
    printf '%s\n' "$lout" | tail -n 3 | sed 's/^/[loop-runner]   /'
    result="$(jget "$(cat "$vf" 2>/dev/null || true)" result)"
    rm -f "$vf"
    if [ "$lrc" -eq 0 ] && [ "$result" = "landed" ]; then
      bash "$HERE/close-tasks.sh" mark --file "$TASKS_FILE" --row "$ROWTEXT" --state done >/dev/null 2>&1 \
        || log "warning: landed $slug but could not mark its row done"
      bash "$HERE/lanes.sh" remove "$lane" --force >/dev/null 2>&1 || log "warning: could not remove lane $lane"
      set_fail "$slug" 0
      LANDED_N=$((LANDED_N + 1))
      title="${ROWTEXT%% "$EM"*}"
      LANDED_TITLES="$LANDED_TITLES${LANDED_TITLES:+; }$(printf '%s' "$title" | tr -d '"\\`' | cut -c1-50)"
      log "landed $slug"
    elif [ "$lrc" -eq 3 ] || [ "$lrc" -eq 6 ]; then
      bash "$HERE/close-tasks.sh" mark --file "$TASKS_FILE" --row "$ROWTEXT" --state open >/dev/null 2>&1 || true
      log "warning: merge-queue.sh exited $lrc for $slug (merge lease held or target dirty on the lane's paths); lane $lane stays, retry next run"
      break
    else
      fail_item "$slug" "merge-queue.sh exited $lrc (${result:-no verdict})"
    fi
    bash "$HERE/lease.sh" renew orchestrator --holder "$HOLDER" --ttl 7200 >/dev/null 2>&1 || true
  done

  # One line to an overseer session, only when something changed. The prompt goes on
  # stdin because --allowed-tools is variadic and would swallow a trailing argument.
  who="$(cfg pipeline.loop.overseer)"
  if [ -n "$who" ] && [ $((LANDED_N + PARKED + QUESTIONS)) -gt 0 ]; then
    nxt_slug="$(jget "$(row_next)" slug)"
    summary="loop: landed $LANDED_N${LANDED_TITLES:+ ($LANDED_TITLES)}, parked $PARKED, questions $QUESTIONS, next ${nxt_slug:-none}"
    set +e
    printf 'Send %s this exact text: %s' "$who" "$summary" | "${RUNNER_CLAUDE_BIN:-claude}" -p --model haiku --allowed-tools "ToolSearch,SendMessage" >/dev/null 2>&1
    orc=$?
    set -e
    [ "$orc" -eq 0 ] && log "told $who: $summary" || log "warning: could not send to $who; the files remain the record ($summary)"
  fi

  record_tick
  log "done: landed $LANDED_N, parked $PARKED, questions $QUESTIONS."
  exit 0
fi

# ── batch mode ──────────────────────────────────────────────────────────────────────────
# Batch size: flag > project.json batch_size > project.json max_items > 5.
if [ -z "$BATCH" ] && command -v jq >/dev/null 2>&1 && [ -f "$PROJECT_JSON" ]; then
  BATCH="$(jq -r '.pipeline.loop.batch_size // .pipeline.loop.max_items // empty' "$PROJECT_JSON" 2>/dev/null || true)"
fi
[ -n "$BATCH" ] || BATCH=5

case "$BATCH" in ''|*[!0-9]*) echo "batch size must be a positive integer, got: '$BATCH'" >&2; exit 2 ;; esac
[ "$BATCH" -ge 1 ] || { echo "batch size must be >= 1" >&2; exit 2; }
case "$FRESH" in yes|no) ;; *) echo "--fresh must be yes or no" >&2; exit 2 ;; esac
case "$ENGINE" in claude|codex) ;; *) echo "--engine must be claude or codex" >&2; exit 2 ;; esac
[ -f "$TASKS_FILE" ] || { echo "[loop-runner] no $TASKS_FILE at repo root — nothing to run."; exit 0; }

# Count pending ('- [ ] ') rows. Always exits 0 (grep -c prints 0 + exits 1 on no match).
pending() { local n; n="$(grep -cE '^- \[ \] ' "$TASKS_FILE" 2>/dev/null || true)"; echo "${n:-0}"; }

# Build + run one batch of up to $1 items in a fresh headless process.
run_batch() {
  local n="$1"
  local prompt="Use the brainstorm-toolkit sdlc skill in queue mode (--queue ${n}) over the pending TASKS.md backlog: process up to ${n} pending items, then stop. Durable state is under .claude/pipeline/ and TASKS.md — read your position from disk; do NOT resume any prior session, and make NO git commits."
  local -a cmd
  if [ "$ENGINE" = "claude" ]; then
    # --allowed-tools auto-approves these for unattended runs (mirrors docs/AUTONOMOUS-DISCOVERY.md).
    cmd=(claude -p --allowed-tools "Bash,Read,Write,Edit,Glob,Grep,Skill,TodoWrite,WebSearch,WebFetch")
    [ -n "$MODEL" ] && cmd+=(--model "$MODEL")
  else
    cmd=(codex exec --ephemeral --full-auto)   # --ephemeral: don't persist the rollout
    [ -n "$MODEL" ] && cmd+=(-m "$MODEL")
  fi
  # shellcheck disable=SC2206
  [ -n "${LOOP_RUNNER_EXTRA:-}" ] && cmd+=(${LOOP_RUNNER_EXTRA})
  cmd+=("$prompt")
  if [ "$DRY_RUN" = "1" ]; then printf '[dry-run] '; printf '%q ' "${cmd[@]+"${cmd[@]}"}"; printf '\n'; return 0; fi
  "${cmd[@]+"${cmd[@]}"}"
}

# --fresh no: whole queue in one process, no context reset.
if [ "$FRESH" = "no" ]; then
  p="$(pending)"; [ "$p" -gt 0 ] || { echo "[loop-runner] no pending items."; exit 0; }
  echo "[loop-runner] --fresh no: whole queue ($p items) in one $ENGINE process (no context reset)."
  if [ "$DRY_RUN" = "1" ]; then run_batch "$p"; exit 0; fi
  run_batch "$p" || { echo "[loop-runner] run failed." >&2; exit 1; }
  exit 0
fi

# Batch-handoff loop: a fresh process per X items.
echo "[loop-runner] batch-handoff: $(pending) pending; X=$BATCH; engine=$ENGINE${DRY_RUN:+ (dry-run)}"
if [ "$DRY_RUN" = "1" ]; then run_batch "$BATCH"; exit 0; fi
batch_no=0
while [ "$(pending)" -gt 0 ]; do
  batch_no=$((batch_no + 1)); before="$(pending)"
  echo "[loop-runner] batch #$batch_no — $before pending — launching fresh $ENGINE process (X=$BATCH)"
  if ! run_batch "$BATCH"; then
    echo "[loop-runner] batch #$batch_no failed — stopping." >&2; exit 1
  fi
  after="$(pending)"
  if [ "$after" -ge "$before" ]; then
    echo "[loop-runner] no progress ($before -> $after pending) — stopping to avoid a spin." >&2
    echo "[loop-runner] remaining items may be parked/blocked; check /sdlc-status." >&2
    exit 1
  fi
done
echo "[loop-runner] queue drained after $batch_no batch(es)."
