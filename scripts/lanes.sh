#!/usr/bin/env bash
# brainstorm-toolkit — one git worktree and branch per writing agent (a "lane").
#
# WHY THIS EXISTS: two agents writing in one working folder fail each other's
# test gates with half-finished files, stage into one index, and race on every
# commit. A lane gives each writer its own folder, index and branch; read-only
# agents (research, review, measurement) need none and stay in the shared
# folder. Lanes are short-lived: open one per task, land it through
# scripts/merge-queue.sh, remove it.
#
# WHY A COPY STEP: a new worktree holds tracked files only -- no .env, no
# node_modules, no virtualenv. List what a lane needs in .worktreeinclude at
# the repo root (one path or glob per line, relative to the root, `#` comments;
# the same file Claude Code reads for `--worktree`). Absolute paths and `..`
# are refused so a lane can never be seeded from outside the repo. List only
# what a lane cannot rebuild cheaply and may legitimately hold: .env, local
# config, small gitignored test inputs. Keep large or private data out of it
# (a capture folder, a production export): copying it into every lane spreads
# it, and a test that needs it is better taught to skip when it is absent.
#
# WHY A SETUP HOOK: copied dependency folders are often not portable. A
# Python venv holds absolute paths and links into a cache, and on a Windows
# drive under WSL (/mnt/c, /mnt/e) a fresh worktree's first `uv sync` was
# measured to produce a broken venv (pygments and starlette failed to import,
# 2026-11-15); `uv sync --locked --reinstall --link-mode=copy` fixed it. So
# do not copy .venv; set .claude/project.json pipeline.parallel.lane_setup to
# the command that builds it, e.g.
#   "uv sync --locked --directory engine --link-mode=copy"
# (add --reinstall on a /mnt drive). node_modules is the same: prefer
# `npm --prefix portal ci` (or pnpm/yarn with a frozen lock) in lane_setup to
# copying the folder; copy it only when installs are slow and the tree holds
# no absolute paths. `create` runs lane_setup with `bash -c` in the new
# worktree's root after the copy step; merge-queue.sh runs it in its clean
# checkout too.
#
# WHY A COMPLETION MARKER: an install killed part-way (a caller's timeout hit
# `npm ci` on /mnt/e, 2026-11-22) left a half-installed lane that nothing
# noticed. Setup now counts as done only when the command exits 0 AND no
# package-lock.json folder has a node_modules without the
# node_modules/.package-lock.json npm writes at the end of an install; then it
# writes <git-dir>/lane-setup.done. A failure or a half install is retried
# pipeline.parallel.lane_setup_retries times (default 1). `check` reads the
# marker, so a lane whose setup was interrupted is caught before work starts.
# A lane made before the marker existed reports "never finished" until
# `lanes.sh setup <lane>` runs once there. npm 6 writes no
# node_modules/.package-lock.json: on npm 6, leave npm out of lane_setup.
#
# Subcommands:
#
#   lanes.sh create <name> [--base REF] [--dir PATH] [--no-setup]
#                    [--brief PATH] [--no-task-row]
#     New branch lane/<name> at REF (default: the main worktree's HEAD), in a
#     worktree at PATH (default: <repo-parent>/<repo>.lanes/<name>, a sibling,
#     so the main folder never sees the lane as untracked files). Copies the
#     .worktreeinclude entries, then runs pipeline.parallel.lane_setup there
#     unless --no-setup. Prints "lane=<name> branch=<b> base=<sha> path=<p>"
#     (path last, so `sed 's/.*path=//'` reads it; base is the expected tip
#     to put in the lane's brief).
#     If the setup command fails the lane is kept and the exit is 3.
#     Then records the lane as an active TASKS.md row ("lane: <name> -- <brief
#     or 'no brief'>", once per lane) so the work stays visible after the
#     session ends; merge-queue.sh ticks it on landing. Skipped by
#     --no-task-row, pipeline.tasks.lane_rows false, or no TASKS.md in the main
#     worktree. A failure there warns and never fails the create.
#   lanes.sh copy-includes <dest>
#     Only the copy step, from the main worktree into <dest>; merge-queue.sh
#     uses it to seed its clean checkout.
#   lanes.sh setup <dest>
#     Only the setup step: run pipeline.parallel.lane_setup in <dest> (no-op
#     when unset), with the completion check and retries. merge-queue.sh uses
#     it too.
#   lanes.sh check <dest>
#     Exit 0 when the setup is complete (or none is configured), 3 when it never
#     finished or an npm install is half done, naming what is missing.
#   lanes.sh list [--target BRANCH] [--stale-after MINUTES]
#     One line per lane, tab-separated: name, branch, path, unlanded=<commits
#     not yet on the target>, quiet=<N>m (minutes since the lane's branch last
#     moved: created, committed or rebased, from its reflog; "unknown" without
#     one), held-until=<value> for a held lane, and STALE for a lane quiet for
#     MINUTES or more (default 60) that is not held. STALE is for the reader:
#     nothing polls and no exit code changes. It cannot see uncommitted edits
#     or a runner in mid-call, so check `runner.sh status` before acting.
#   lanes.sh held <name> --until <YYYY-MM-DD|lane>
#     Record that the lane waits for a date or for another open lane. A record
#     only: it releases and blocks nothing. It lives in the lane's git dir, so
#     `remove` drops it.
#   lanes.sh unheld <name>
#     Clear the hold.
#   lanes.sh reviewed <name> <sha> [--verdict accept|fix|reject]
#                     [--reviewer-model M]
#     Record a reviewer's verdict (default accept) on that commit of the lane,
#     in <state>/reviews.tsv. The latest row wins. merge-queue.sh reads it when
#     pipeline.parallel.review_required_paths is set.
#   lanes.sh reserve-migration <name> [--dir <versions dir>] [--target BRANCH]
#     Take the next migration number: one above the highest among the target's
#     files in the folder and the open reservations. Recorded in
#     <state>/reservations.tsv. --dir defaults to
#     pipeline.parallel.migrations_dir.
#   lanes.sh release-migration <name> [--number N]
#     Drop the lane's reservations (or only number N). `remove` does this too.
#   lanes.sh sync <name> [--target BRANCH]
#     Rebase the lane on the target now ("rebase early"): small conflicts found
#     today are cheaper than large ones at landing. On conflict it aborts the
#     rebase, prints the files, exits 2 -- it never resolves anything.
#   lanes.sh verify <name> --owned <glob>... [--base REF] [--target BRANCH]
#     Scope check: exit 1, naming the files, when the lane's diff against its
#     base (REF, else the merge-base with the target) touches a path matching
#     none of the globs. `*` matches across `/`, so `engine/*` is a subtree.
#     Exit 2 (not "in scope") when the diff itself fails, e.g. a bad --base.
#     Then prints "tests changed: <n>" and each changed file that looks like
#     a test by name with its +added -removed line counts: a reading list for
#     the reviewer. It never changes the exit code.
#   lanes.sh remove <name> [--force] [--target BRANCH]
#     Remove the worktree and branch. Refuses (exit 1) while the lane has
#     commits whose changes are not on the target or uncommitted edits, unless
#     --force. "On the target" means git cherry (a lane landed by rebase counts)
#     OR every path the lane changed already equals the lane's version on the
#     target (a lane landed combined with other work). Lost content still refuses.
#
#   lanes.sh sweep-locks [--dry-run]
#     Remove the stale git index.lock of the main worktree and of each lane worktree
#     (<git-dir>/index.lock and <git-dir>/worktrees/*/index.lock), one worktree at a
#     time. A lock held by a killed process blocks every commit in that folder until
#     someone deletes it, and a busy repo almost always has some other git running,
#     so "no git process anywhere" would never be true. Where /proc has per-process
#     working directories (Linux, WSL), a lock goes only when it is empty, more than
#     60 seconds old, and no `git` process has its working directory inside that
#     worktree; a non-empty lock older than 10 minutes is only warned about. Where it
#     does not (Git Bash, macOS) the older rule stands: a lock more than 10 minutes
#     old goes only when no `git` process runs at all, and without pgrep it only
#     warns. One line per decision. --dry-run says what would be removed and removes
#     nothing. It is not gated by pipeline.loop.lock_reaper: the scripts that call it
#     on a timer check that key first.
#
#   lanes.sh doctor [--keep] [--threshold-min N]
#     Prove the repo is ready for lanes before the first real one. Creates a
#     trial lane `onboard-trial` (--no-setup --no-task-row), runs lane_setup
#     there with its retries, times the lane's test command (fast_test_command,
#     else test.unit; `bash -c`, 10-minute cap) against N minutes (default 5),
#     checks the runner allowlist with `runner.sh check-allowlist`, lists commit
#     hooks without running them (.claude/settings.json PreToolUse entries that
#     mention `git commit`, a non-sample .git/hooks/pre-commit, .husky/,
#     .pre-commit-config.yaml), and suggests leases from compose `ports:` and a
#     DATABASE_URL key in .env.example (line matching: it says `skip` when unsure).
#     A WorktreeCreate hook is reported as a warning on worktree-create, because
#     Claude Code then skips .worktreeinclude for its own worktrees. Removes the
#     lane at the end unless --keep. One line per check:
#       doctor: <check> ok|warn|fail|skip <detail>
#     with check one of setup, tests, allowlist, hooks, worktree-create, leases,
#     loop (reads the event log and lease table: skip with no loop.tick ever recorded,
#     warn when the last is 3 hours old or more, fail when the `orchestrator` lease is
#     held by loop-runner and expired over an hour ago, i.e. a run died holding it),
#     then `doctor-complete: fail=<n> warn=<n>`. Exit 0 with no fail, 1 with any.
#     It never runs, edits or bypasses a project hook, and leaves no lane,
#     branch, TASKS.md row or event behind.
#
# Environment: LANES_NO_EVENTS=1 makes create and remove write no lane.opened or
# lane.closed event (doctor sets it for its trial lane).
#
# --target defaults to the branch checked out in the main worktree.
set -euo pipefail

usage() { sed -n '48,160p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[ $# -ge 1 ] || usage
SUB="$1"; shift

NAME=""; BASE=""; DIR=""; TARGET=""; FORCE=0; SETUP=1; OWNED=(); UNTIL=""
SHA=""; VERDICT="accept"; NUMBER=""; REVIEWER_MODEL=""; STALE_AFTER=60
BRIEF=""; TASK_ROW=1; KEEP=0; THRESH_MIN=5; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base)   BASE="${2:-}"; shift 2 ;;
    --dir)    DIR="${2:-}"; shift 2 ;;
    --target) TARGET="${2:-}"; shift 2 ;;
    --force)  FORCE=1; shift ;;
    --until)  [ -n "${2:-}" ] || { echo "lanes.sh: --until needs a date or a lane" >&2; exit 2; }
              UNTIL="$2"; shift 2 ;;
    --verdict) [ -n "${2:-}" ] || { echo "lanes.sh: --verdict needs a value" >&2; exit 2; }
              VERDICT="$2"; shift 2 ;;
    --reviewer-model) [ -n "${2:-}" ] || { echo "lanes.sh: --reviewer-model needs a value" >&2; exit 2; }
              REVIEWER_MODEL="$2"; shift 2 ;;
    --number)[ -n "${2:-}" ] || { echo "lanes.sh: --number needs a value" >&2; exit 2; }
              NUMBER="$2"; shift 2 ;;
    --stale-after) case "${2:-}" in ''|*[!0-9]*|0*) echo "lanes.sh: --stale-after needs a whole number of minutes, 1 or more" >&2; exit 2 ;; esac
              STALE_AFTER="$2"; shift 2 ;;
    --no-setup) SETUP=0; shift ;;
    --brief)  [ -n "${2:-}" ] || { echo "lanes.sh: --brief needs a path" >&2; exit 2; }
              BRIEF="$2"; shift 2 ;;
    --no-task-row) TASK_ROW=0; shift ;;
    --keep)   KEEP=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --threshold-min) case "${2:-}" in ''|*[!0-9.]*|.|*.*.*) echo "lanes.sh: --threshold-min needs a number of minutes" >&2; exit 2 ;; esac
              awk -v t="$2" 'BEGIN{exit !(t > 0)}' || { echo "lanes.sh: --threshold-min must be above 0" >&2; exit 2; }
              THRESH_MIN="$2"; shift 2 ;;
    --owned)  shift
              while [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; do OWNED+=("$1"); shift; done
              [ "${#OWNED[@]}" -gt 0 ] || { echo "lanes.sh: --owned needs at least one glob" >&2; exit 2; } ;;
    -h|--help) usage ;;
    --*) echo "lanes.sh: unknown flag $1" >&2; usage ;;
    *) if [ -z "$NAME" ]; then NAME="$1"
       elif [ "$SUB" = "reviewed" ] && [ -z "$SHA" ]; then SHA="$1"
       else echo "lanes.sh: unexpected argument $1" >&2; usage; fi
       shift ;;
  esac
done

common="$(git rev-parse --git-common-dir 2>/dev/null)" || { echo "lanes.sh: not inside a git repository" >&2; exit 2; }
MAIN="$(cd "$(dirname "$common")" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${PARALLEL_STATE_DIR:-$MAIN/.claude/parallel}"
RESERVATIONS="$STATE/reservations.tsv"  # lane, number, folder, ts
[ -n "$TARGET" ] || TARGET="$(git -C "$MAIN" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"

valid_name() {
  case "$1" in ''|*[!A-Za-z0-9._-]*|.*) echo "lanes.sh: lane name must match [A-Za-z0-9._-]+ and not start with a dot" >&2; exit 2 ;; esac
}

# Path of the worktree whose branch is lane/<name>, empty if none.
lane_path() {
  git -C "$MAIN" worktree list --porcelain | awk -v b="refs/heads/lane/$1" '
    /^worktree /{p=substr($0,10)} $0=="branch " b && !f {print p; f=1}'
}

# Append one event (scripts/events.py). Never fails the command that did the work.
emit_event() {
  local py
  [ -z "${LANES_NO_EVENTS:-}" ] || return 0
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  "$py" "$HERE/events.py" emit "$STATE" "$@" >/dev/null || true
}

# A lane's identity, in its git dir (so `remove` drops it): "<lane_id> <base>".
# The random suffix keeps two lanes that reuse one name apart in the reports.
lane_id_file() {
  local g; g="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$g" ] || return 1
  printf '%s/lane-id' "$g"
}
read_lane_id() {  # $1 = worktree ("" if none), $2 = name. Sets LANE_ID, LANE_BASE.
  local f py; LANE_ID=""; LANE_BASE=""
  if [ -n "$1" ] && f="$(lane_id_file "$1")" && [ -f "$f" ]; then read -r LANE_ID LANE_BASE < "$f" || true; fi
  # The worktree is gone, and its id file with it: ask the stream. A worktree
  # that is there without the file is a lane made before ids existed.
  if [ -z "$LANE_ID" ] && { [ -z "$1" ] || [ ! -d "$1" ]; }; then
    if py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ]; then
      LANE_ID="$("$py" "$HERE/events.py" recorded-id "$STATE" "$2" | tr -d '\r')" || LANE_ID=""
    fi
  fi
  [ -n "$LANE_ID" ] || LANE_ID="$2"  # a lane made before ids existed
}
lane_area() { printf '%s' "${1%%[-._]*}"; }

copy_includes() {
  local dest="$1" inc="$MAIN/.worktreeinclude" line rel
  [ -f "$inc" ] || return 0
  shopt -s nullglob dotglob; shopt -s globstar 2>/dev/null || true  # globstar: bash 4+
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"; line="$(printf '%s' "$line" | sed 's/[[:space:]]*$//; s/^[[:space:]]*//')"
    [ -n "$line" ] || continue
    case "$line" in /*|*..*) echo "lanes.sh: skipping unsafe .worktreeinclude entry: $line" >&2; continue ;; esac
    line="${line%/}"
    # shellcheck disable=SC2086  # the glob is the point
    for src in "$MAIN"/$line; do
      [ -e "$src" ] || continue
      rel="${src#"$MAIN"/}"
      mkdir -p "$dest/$(dirname "$rel")"
      cp -R "$src" "$dest/$(dirname "$rel")/"
      echo "copied: $rel"
    done
  done < "$inc"
  shopt -u nullglob dotglob; shopt -u globstar 2>/dev/null || true
}

# False only when pipeline.tasks.lane_rows is set to false.
lane_rows_enabled() {
  local cfg="$MAIN/.claude/project.json" py
  [ -f "$cfg" ] || return 0
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  "$py" - "$cfg" <<'PYEOF' 2>/dev/null
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))["pipeline"]["tasks"]["lane_rows"]
except Exception:
    v = True
sys.exit(1 if v is False else 0)
PYEOF
  [ $? -ne 1 ]
}

# The configured lane_setup command, empty when unset.
setup_cmd() {
  local cfg="$MAIN/.claude/project.json" py here
  [ -f "$cfg" ] || return 0
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  py="$(bash "$here/py.sh" --print 2>/dev/null)" || return 0
  [ -n "$py" ] || return 0
  "$py" - "$cfg" <<'PYEOF' 2>/dev/null || true
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(0)
v = ((d.get("pipeline") or {}).get("parallel") or {}).get("lane_setup")
print(v if isinstance(v, str) else "")
PYEOF
}

# pipeline.parallel.lane_setup_retries: a whole number 0-5, default 1.
setup_retries() {
  local cfg="$MAIN/.claude/project.json" py here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  { [ -f "$cfg" ] && py="$(bash "$here/py.sh" --print 2>/dev/null)" && [ -n "$py" ]; } || { echo 1; return 0; }
  "$py" - "$cfg" <<'PYEOF' 2>/dev/null || echo 1
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))["pipeline"]["parallel"]["lane_setup_retries"]
except Exception:
    v = 1
print(v if isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 5 else 1)
PYEOF
}

setup_marker() {
  local g; g="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$g" ] || return 1
  printf '%s/lane-setup.done' "$g"
}

# Folders (relative to $1) with a package-lock.json whose node_modules exists
# but lacks node_modules/.package-lock.json: an npm install that started and
# did not finish. Depth 3, never inside node_modules.
npm_half_installed() {
  local lock d
  while IFS= read -r lock; do
    d="$(dirname "$lock")"
    [ -d "$d/node_modules" ] && [ ! -f "$d/node_modules/.package-lock.json" ] || continue
    # Only a node_modules holding packages counts; .cache/.vite alone are tool caches.
    [ -n "$(ls "$d/node_modules" 2>/dev/null | head -n 1)" ] && printf '%s\n' "${d#"$1"/}"
  done < <(find "$1" -maxdepth 3 -name node_modules -prune -o -name package-lock.json -print 2>/dev/null)
  return 0
}

run_setup() {  # $1 = worktree root. Returns 0 when the setup completed.
  local cmd tries n=0 rc half marker
  cmd="$(setup_cmd)"
  marker="$(setup_marker "$1")" || { echo "lanes.sh: $1 is not a git checkout" >&2; return 2; }
  rm -f "$marker"
  if [ -z "$cmd" ]; then printf 'none\n' > "$marker"; return 0; fi
  tries=$(( $(setup_retries) + 1 ))
  while :; do
    n=$((n + 1))
    echo "lane setup in $1 (attempt $n of $tries): $cmd"
    # No set +e/-e toggling here: a caller already under set +e must keep it.
    if (cd "$1" && bash -c "$cmd"); then rc=0; else rc=$?; fi
    half="$(npm_half_installed "$1")"
    if [ "$rc" -eq 0 ] && [ -z "$half" ]; then
      printf '%s\n' "$cmd" > "$marker"
      return 0
    fi
    [ -n "$half" ] && echo "lanes.sh: npm install incomplete in: $(printf '%s' "$half" | tr '\n' ' ')" >&2
    [ "$rc" -ne 0 ] || rc=3
    [ "$n" -lt "$tries" ] || return "$rc"
    echo "lanes.sh: setup failed (exit $rc); retrying" >&2
  done
}

# 0 = setup complete or none configured; 3 = not finished, with the reason.
check_setup() {
  local half marker cmd
  marker="$(setup_marker "$1")" || { echo "lanes.sh: $1 is not a git checkout"; return 2; }
  cmd="$(setup_cmd)"
  if [ -n "$cmd" ] && [ ! -f "$marker" ]; then
    echo "setup incomplete: lane_setup never finished in $1 (run: lanes.sh setup $1)"; return 3
  fi
  # The marker holds the command that ran; a lane set up under another one is stale.
  if [ -n "$cmd" ] && [ "$(cat "$marker" 2>/dev/null)" != "$cmd" ]; then
    echo "setup incomplete: lane_setup changed since this lane was set up (run: lanes.sh setup $1)"; return 3
  fi
  half="$(npm_half_installed "$1")"
  if [ -n "$half" ]; then
    echo "setup incomplete: npm install half done in: $(printf '%s' "$half" | tr '\n' ' ')(run: lanes.sh setup $1)"; return 3
  fi
  echo "setup complete: $1"
}

held_marker() {  # $1 = worktree root
  local g; g="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" && [ -n "$g" ] || return 1
  printf '%s/lane-held' "$g"
}

# Minutes since the lane's branch last moved (created, committed, rebased),
# from its reflog: git's own clock, so no file an agent must remember to
# write and no stat/date portability. "unknown" when the reflog has no entry
# or its newest entry is in the future.
quiet_minutes() {  # $1 = lane, $2 = now (epoch seconds)
  local t
  t="$(git -C "$MAIN" log -g -1 --date=unix --format=%gd "refs/heads/lane/$1" 2>/dev/null |
       sed -n 's/.*@{\([0-9][0-9]*\)}$/\1/p')" || t=""
  if [ -n "$t" ] && [ "$2" -ge "$t" ]; then printf '%sm' "$(( ($2 - t) / 60 ))"; else printf 'unknown'; fi
}

# True when a path looks like a test by name. A reading aid for the reviewer,
# never a gate: a project that names tests another way gives its verifier the
# test paths in the brief.
is_test_path() {
  local lower; lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "/$lower" in */test/*|*/tests/*|*/__tests__/*|*/spec/*|*/specs/*|*/e2e/*) return 0 ;; esac
  case "${1##*/}" in test_*|*_test.*|*.test.*|*.spec.*|*_spec.*|*Test.*|*Tests.*|*Spec.*|conftest.py) return 0 ;; esac
  return 1
}

# The verifier's reading list: changed files that look like tests, with their
# added and removed line counts. It always states a count, 0 included, so a
# project whose tests the name rule misses never reads as "no tests changed".
tests_changed() {  # $1 = lane
  local base="$BASE" stat add del f n=0 list=""
  [ -n "$base" ] || base="$(git -C "$MAIN" merge-base "$TARGET" "lane/$1" 2>/dev/null)" || base=""
  if [ -z "$base" ] ||
     ! stat="$(git -C "$MAIN" -c core.quotePath=false diff --numstat --no-renames "$base" "lane/$1" 2>/dev/null)"; then
    echo "tests changed: unknown (the diff could not be read)"; return 0
  fi
  while IFS=$'\t' read -r add del f; do
    [ -n "$f" ] || continue
    is_test_path "$f" || continue
    n=$((n + 1)); list="$list  $f +$add -$del"$'\n'
  done <<<"$stat"
  echo "tests changed: $n (matched by name; read each diff, a removed or changed check needs a reason)"
  printf '%s' "$list"
}

unlanded() {  # commits on lane/<name> whose patch is not on TARGET
  git -C "$MAIN" cherry "$TARGET" "lane/$1" 2>/dev/null | grep -c '^+' || true
}

# Paths the lane changed against its base: --base REF, else the merge-base
# with the target.
lane_changed() {
  local base="$BASE"
  [ -n "$base" ] || base="$(git -C "$MAIN" merge-base "$TARGET" "lane/$1")" || return 1
  git -C "$MAIN" diff --name-only --no-renames "$base" "lane/$1"
}

# True when every path the lane changed already has the lane's content on the
# TARGET -- the lane landed combined with other changes or rebased, so git cherry
# still lists its commits. Content that would be lost makes this false.
content_landed() {
  local paths path; paths="$(lane_changed "$1")" || return 1
  [ -n "$paths" ] || return 0
  local args=(); while IFS= read -r path; do args+=("$path"); done <<<"$paths"
  git -C "$MAIN" diff --quiet "$TARGET" "lane/$1" -- "${args[@]}"
}

# pipeline.parallel.migrations_dir, empty when unset.
configured_migrations_dir() {
  local cfg="$MAIN/.claude/project.json" py
  [ -f "$cfg" ] || return 0
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  "$py" - "$cfg" <<'PYEOF' 2>/dev/null | tr -d '\r' || true
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(0)
v = ((d.get("pipeline") or {}).get("parallel") or {}).get("migrations_dir")
print(v if isinstance(v, str) else "")
PYEOF
}

# One writer of reservations.tsv at a time, so two lanes never get one number.
# The lease is released on exit.
RESERVATIONS_HOLDER=""
# A function, not a trap string: a path with a quote in it must not break it.
release_reservations() {
  (cd "$MAIN" && PARALLEL_STATE_DIR="$STATE" bash "$HERE/lease.sh" release migration-reservations --holder "$RESERVATIONS_HOLDER") >/dev/null 2>&1 || true
}
lock_reservations() {
  local i
  RESERVATIONS_HOLDER="lanes-$$"
  mkdir -p "$STATE"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if (cd "$MAIN" && PARALLEL_STATE_DIR="$STATE" bash "$HERE/lease.sh" acquire migration-reservations --holder "$RESERVATIONS_HOLDER" --ttl 60) >/dev/null 2>&1; then
      trap release_reservations EXIT
      return 0
    fi
    sleep 1
  done
  echo "lanes.sh: the migration-reservations lease is busy; re-run" >&2
  exit 3
}

drop_reservations() {  # $1 = lane, $2 = number or empty for all. Prints each dropped row.
  [ -f "$RESERVATIONS" ] || return 0
  local lane num dir ts keep="$RESERVATIONS.$$"
  : > "$keep"
  while IFS=$'\t' read -r lane num dir ts; do
    if [ "$lane" = "$1" ] && { [ -z "$2" ] || [ "$((10#$num))" -eq "$((10#$2))" ]; }; then
      echo "released: $num lane=$lane dir=$dir"
    else
      printf '%s\t%s\t%s\t%s\n' "$lane" "$num" "$dir" "$ts" >> "$keep"
    fi
  done < "$RESERVATIONS"
  mv "$keep" "$RESERVATIONS"
}

DOCTOR_FAIL=0; DOCTOR_WARN=0
doctor_line() {  # check status detail
  printf 'doctor: %s %s %s\n' "$1" "$2" "$3"
  case "$2" in fail) DOCTOR_FAIL=$((DOCTOR_FAIL + 1)) ;; warn) DOCTOR_WARN=$((DOCTOR_WARN + 1)) ;; esac
}

# A path in the form the interpreter and bash -c callers on this platform can open.
native_path() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi; }

# A dotted path in the project's project.json ("pipeline.parallel.fast_test_command"):
# a string, or a list joined with commas; empty when unset or not readable.
cfg_path() {
  local cfg="$MAIN/.claude/project.json" py
  [ -f "$cfg" ] || return 0
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  "$py" - "$cfg" "$1" <<'PYEOF' 2>/dev/null | tr -d '\r' || true
import json, sys
try:
    v = json.load(open(sys.argv[1], encoding="utf-8"))
    for k in sys.argv[2].split("."):
        v = v[k]
except Exception:
    sys.exit(0)
if isinstance(v, list):
    v = ",".join(str(x) for x in v)
print(v if isinstance(v, str) else "")
PYEOF
}

# Hooks the project settings declare, read as JSON and never run: "precommit" for a
# PreToolUse entry mentioning `git commit`, "worktreecreate" for a WorktreeCreate hook.
settings_hooks() {
  local py f
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  for f in "$MAIN/.claude/settings.json" "$MAIN/.claude/settings.local.json"; do
    [ -f "$f" ] || continue
    "$py" - "$f" <<'PYEOF' 2>/dev/null | tr -d '\r' || true
import json, sys
try:
    h = json.load(open(sys.argv[1], encoding="utf-8")).get("hooks") or {}
except Exception:
    sys.exit(0)
if not isinstance(h, dict):
    sys.exit(0)
if "git commit" in json.dumps(h.get("PreToolUse") or []):
    print("precommit")
if h.get("WorktreeCreate"):
    print("worktreecreate")
PYEOF
  done
}

# Host ports a compose file publishes ("port <n>") and entries it could not read
# ("unsure <file>"): line matching only, no YAML parser.
compose_ports() {
  local f
  for f in docker-compose.yml docker-compose.yaml compose.yml compose.yaml; do
    [ -f "$MAIN/$f" ] || continue
    awk -v f="$f" '
      { gsub(/\r/, "") }
      /^[[:space:]]*#/ { next }
      /^[[:space:]]*ports:[[:space:]]*$/ { inp = 1; next }
      /^[[:space:]]*ports:[[:space:]]*[^[:space:]#]/ { print "unsure " f; inp = 0; next }
      inp {
        if ($0 ~ /^[[:space:]]*$/) next
        if ($0 !~ /^[[:space:]]*-[[:space:]]/) { inp = 0; next }
        s = $0; sub(/^[[:space:]]*-[[:space:]]+/, "", s); sub(/[[:space:]]+#.*$/, "", s)
        gsub(/["\047]/, "", s); sub(/[[:space:]]+$/, "", s)
        if (s ~ /^([0-9.]+:)?[0-9]+:[0-9]+(\/[a-z]+)?$/) { n = split(s, a, ":"); print "port " a[n - 1]; next }
        if (s ~ /^[0-9]+(\/[a-z]+)?$/) next
        print "unsure " f
      }' "$MAIN/$f"
  done
}

# Time $2 (bash -c) in $1 from the interpreter, capped at 600 s. Prints "rc=<n>" or
# "timeout", then the last lines of its output.
doctor_time_cmd() {
  local py bashabs out
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || { echo "nopython"; return 0; }
  bashabs="$(command -v bash)"
  out="$(mktemp)"
  "$py" - "$(native_path "$bashabs")" "$2" "$(native_path "$1")" "$(native_path "$out")" <<'PYEOF' 2>&1 | tr -d '\r' || true
import subprocess, sys
sys.stdout.reconfigure(encoding="utf-8", errors="replace")
bash, cmd, cwd, out = sys.argv[1:5]
try:
    with open(out, "wb") as fh:
        r = subprocess.run([bash, "-c", cmd], cwd=cwd, stdout=fh, stderr=subprocess.STDOUT,
                           encoding="utf-8", errors="replace", timeout=600)
    print("rc=%d" % r.returncode)
except subprocess.TimeoutExpired:
    print("timeout")
except Exception as e:
    print("nopython %s" % e)
try:
    with open(out, encoding="utf-8", errors="replace") as fh:
        for line in fh.read().strip().splitlines()[-3:]:
            print(line)
except Exception:
    pass
PYEOF
  rm -f "$out"
}

# "<status>\t<detail>" for the loop check: the newest loop.tick in <state>/events.v1.jsonl
# and a loop-runner hold on the `orchestrator` lease in <state>/leases.tsv that expired
# over an hour ago (the run that took it died before releasing).
doctor_loop_state() {
  local py now
  py="$(bash "$HERE/py.sh" --print 2>/dev/null)" && [ -n "$py" ] || return 0
  now="${LANES_NOW:-$(date +%s)}"
  "$py" - "$STATE" "$now" <<'PYEOF' 2>/dev/null | tr -d '\r' || true
import calendar, json, os, sys, time
state, now = sys.argv[1], int(sys.argv[2])
last = None
try:
    with open(os.path.join(state, "events.v1.jsonl"), encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if isinstance(ev, dict) and ev.get("type") == "loop.tick":
                last = ev.get("ts") or last
except OSError:
    pass
try:
    with open(os.path.join(state, "leases.tsv"), encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.rstrip("\r\n").split("\t")
            if len(p) >= 3 and p[0] == "orchestrator" and p[1] == "loop-runner" and p[2].isdigit() and now - int(p[2]) > 3600:
                print("fail\tthe orchestrator lease is still held by loop-runner, %d minutes after it expired: a run died without releasing it; run: bash scripts/lease.sh release orchestrator --holder loop-runner" % ((now - int(p[2])) // 60))
                sys.exit(0)
except OSError:
    pass
if not last:
    print("skip\tno loop.tick has been recorded here; the unattended loop has not run")
    sys.exit(0)
try:
    age = (now - calendar.timegm(time.strptime(last, "%Y-%m-%dT%H:%M:%SZ"))) // 60
except ValueError:
    print("skip\tthe last loop.tick has an unreadable timestamp")
    sys.exit(0)
if age >= 180:
    print("warn\tlast loop.tick was %d minutes ago (3 hours or more): check the cron line and .claude/parallel/loop-cron.log" % age)
else:
    print("ok\tlast loop.tick was %d minutes ago" % max(age, 0))
PYEOF
}

doctor_main() {
  local trial="" out rc n tcmd t0 t1 secs res last first found h p loop_state
  local have_commit=1 can_work=1 setup_ok=0

  git -C "$MAIN" rev-parse --verify --quiet HEAD >/dev/null 2>&1 || have_commit=0

  # worktree-create: the trial lane; a leftover one goes first, and only when nothing is lost.
  if [ "$have_commit" -eq 0 ]; then
    doctor_line worktree-create skip "the repo has no commits yet, so a lane has nothing to branch from"
    can_work=0
  else
    if [ -n "$(lane_path onboard-trial)" ] || git -C "$MAIN" show-ref --verify --quiet refs/heads/lane/onboard-trial; then
      if [ -z "$TARGET" ]; then
        doctor_line worktree-create fail "a leftover lane/onboard-trial exists and the main worktree is on a detached HEAD, so its commits cannot be checked; remove it by hand"
        can_work=0
      else
        n="$(unlanded onboard-trial)"
        if [ "$n" -ne 0 ]; then
          doctor_line worktree-create fail "a leftover lane/onboard-trial has $n commit(s) not on $TARGET; land or remove it by hand"
          can_work=0
        else
          (cd "$MAIN" && LANES_NO_EVENTS=1 bash "$HERE/lanes.sh" remove onboard-trial --force) >/dev/null 2>&1 || true
        fi
      fi
    fi
    if [ "$can_work" -eq 1 ]; then
      set +e; out="$(cd "$MAIN" && LANES_NO_EVENTS=1 bash "$HERE/lanes.sh" create onboard-trial --no-setup --no-task-row 2>&1)"; rc=$?; set -e
      if [ "$rc" -ne 0 ]; then
        doctor_line worktree-create fail "lanes.sh create exited $rc: $(printf '%s' "$out" | tail -n 1 | cut -c1-160)"
        can_work=0
      else
        trial="$(printf '%s\n' "$out" | tail -n 1 | sed 's/.*path=//')"
        if settings_hooks | grep -qx worktreecreate; then
          doctor_line worktree-create warn "lane created at $trial, but a WorktreeCreate hook is configured: it replaces Claude Code's worktree creation, so .worktreeinclude is not processed there (lanes.sh still copies it)"
        else
          doctor_line worktree-create ok "lane/onboard-trial created at $trial"
        fi
      fi
    fi
  fi

  # setup: lane_setup with its retries, then the completion check.
  if [ "$can_work" -eq 0 ]; then
    doctor_line setup skip "no trial lane"
  elif [ -z "$(setup_cmd)" ]; then
    doctor_line setup skip "no pipeline.parallel.lane_setup configured"; setup_ok=1
  else
    set +e; out="$(run_setup "$trial" 2>&1)"; rc=$?; set -e
    n="$(printf '%s\n' "$out" | grep -c '^lane setup in ' || true)"
    if [ "$rc" -ne 0 ]; then
      doctor_line setup fail "lane_setup failed (exit $rc) after $n attempt(s): $(printf '%s' "$out" | tail -n 1 | cut -c1-160)"
    else
      set +e; res="$(check_setup "$trial")"; rc=$?; set -e
      if [ "$rc" -eq 0 ]; then doctor_line setup ok "lane_setup finished in $n attempt(s)"; setup_ok=1
      else doctor_line setup fail "$res"; fi
    fi
  fi

  # tests: the lane's own test command, timed.
  first="pipeline.parallel.fast_test_command"; tcmd="$(cfg_path "$first")"
  [ -n "$tcmd" ] || { first="test.unit"; tcmd="$(cfg_path "$first")"; }
  if [ "$can_work" -eq 0 ]; then
    doctor_line tests skip "no trial lane"
  elif [ -z "$tcmd" ]; then
    doctor_line tests skip "no pipeline.parallel.fast_test_command or test.unit configured"
  elif [ "$setup_ok" -eq 0 ]; then
    doctor_line tests skip "lane setup did not finish, so a test run would only repeat that failure"
  else
    t0="$(date +%s)"
    res="$(doctor_time_cmd "$trial" "$tcmd")"
    t1="$(date +%s)"; secs=$((t1 - t0))
    last="$(printf '%s\n' "$res" | sed -n '2,$p' | tail -n 1 | cut -c1-160)"
    case "$(printf '%s\n' "$res" | head -n 1)" in
      rc=0)
        if awk -v e="$secs" -v t="$THRESH_MIN" 'BEGIN{exit !(e > t * 60)}'; then
          doctor_line tests warn "$first took ${secs}s, over the ${THRESH_MIN}-minute threshold: keep it as gate_command and name a faster subset for fast_test_command"
        else
          doctor_line tests ok "$first passed in ${secs}s (threshold ${THRESH_MIN} min)"
        fi ;;
      rc=*) doctor_line tests fail "$first exited ${res%%$'\n'*} in a fresh lane after ${secs}s: ${last:-no output}" ;;
      timeout) doctor_line tests fail "$first did not finish in 600s, the runner's Bash limit: name a subset for fast_test_command" ;;
      *) doctor_line tests skip "no working python interpreter to time the command (see scripts/py.sh)" ;;
    esac
  fi

  # allowlist: one rule, one expression, in runner.sh.
  if [ -z "$(cfg_path pipeline.parallel.runner.allowed_tools)" ]; then
    doctor_line allowlist skip "no pipeline.parallel.runner.allowed_tools configured"
  else
    set +e; out="$(cd "$MAIN" && CLAUDE_PROJECT_DIR="$MAIN" bash "$HERE/runner.sh" check-allowlist 2>&1)"; rc=$?; set -e
    if [ "$rc" -eq 0 ]; then doctor_line allowlist ok "every entry can match"
    else doctor_line allowlist fail "can never match (a ':*' prefix ending in '/'): $(printf '%s\n' "$out" | grep '^  Bash(' | sed 's/^ *//' | tr '\n' ' ')"; fi
  fi

  # hooks: read, never run.
  found=""
  settings_hooks | grep -qx precommit && found="$found a PreToolUse hook on git commit in .claude/settings.json;"
  h="$(git -C "$MAIN" rev-parse --git-path hooks/pre-commit 2>/dev/null || true)"
  if [ -n "$h" ]; then case "$h" in /*|[A-Za-z]:*) ;; *) h="$MAIN/$h" ;; esac; fi
  { [ -z "$h" ] || [ ! -f "$h" ]; } || found="$found a pre-commit git hook;"
  [ ! -d "$MAIN/.husky" ] || found="$found .husky/;"
  [ ! -f "$MAIN/.pre-commit-config.yaml" ] || found="$found .pre-commit-config.yaml;"
  if [ -n "$found" ]; then
    doctor_line hooks warn "commit hooks found:$found every lane commit pays for them (doctor did not run them; time one by hand where a suite runs there)"
  else
    doctor_line hooks ok "no commit hooks found"
  fi

  # leases: suggestions only.
  found=""
  out="$(compose_ports)"
  for p in $(printf '%s\n' "$out" | sed -n 's/^port //p' | sort -un); do found="$found port-$p"; done
  n="$(printf '%s\n' "$out" | grep -c '^unsure ' || true)"
  if [ -f "$MAIN/.env.example" ] && grep -Eq '^[[:space:]]*(export[[:space:]]+)?[A-Za-z0-9_]*DATABASE_URL[[:space:]]*=' "$MAIN/.env.example"; then
    found="$found database"
  fi
  if [ -n "$found" ]; then
    res=""; [ "$n" -eq 0 ] || res=" ($n compose entries not read)"
    doctor_line leases ok "suggest leases (scripts/lease.sh):$found$res"
  elif [ "$n" -gt 0 ]; then
    doctor_line leases skip "a compose file publishes ports in a form this check cannot read; name the ports by hand"
  else
    doctor_line leases ok "no published ports or DATABASE_URL found"
  fi

  # loop: is the unattended loop alive? Read-only: the event log and the lease table.
  loop_state="$(doctor_loop_state)"
  case "${loop_state%%$'\t'*}" in
    skip|ok|warn|fail) doctor_line loop "${loop_state%%$'\t'*}" "${loop_state#*$'\t'}" ;;
    *) doctor_line loop skip "no working python interpreter to read the event log (see scripts/py.sh)" ;;
  esac

  # The trial lane goes unless --keep. force: setup leaves untracked files in it.
  if [ "$can_work" -eq 1 ] && [ "$KEEP" -eq 0 ]; then
    (cd "$MAIN" && LANES_NO_EVENTS=1 bash "$HERE/lanes.sh" remove onboard-trial --force) >/dev/null 2>&1 \
      || doctor_line cleanup warn "could not remove the trial lane; run: bash scripts/lanes.sh remove onboard-trial --force"
  fi
}

# Where a process's working directory can be read (Linux and WSL). Git Bash has a /proc
# that shows only its own emulated processes, so it does not count.
have_proc_cwd() { [ "$(uname -s 2>/dev/null)" = Linux ] && [ -d /proc/self ] && [ -r /proc/self/cwd ]; }

# Success when some `git` process has its working directory in or under $1.
git_cwd_in() {
  local p c d
  d="$(cd "$1" 2>/dev/null && pwd -P)" || d="$1"
  for p in /proc/[0-9]*; do
    case "$(cat "$p/comm" 2>/dev/null || true)" in git|git-*) ;; *) continue ;; esac
    c="$(readlink "$p/cwd" 2>/dev/null || true)"
    case "$c" in "$d"|"$d"/*|"$1"|"$1"/*) return 0 ;; esac
  done
  return 1
}

# Seconds since $1 was last modified, empty when it cannot be read.
file_age_s() {
  local m now
  m="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || true)"
  case "$m" in ''|*[!0-9]*) return 0 ;; esac
  now="${LANES_NOW:-$(date +%s)}"
  echo "$((now - m))"
}

sweep_locks() {
  local gd f wt n age verb="removed" proc=0
  gd="$(git -C "$MAIN" rev-parse --git-common-dir)"
  case "$gd" in /*|[A-Za-z]:*) ;; *) gd="$MAIN/$gd" ;; esac
  [ "$DRY" -eq 0 ] || verb="would remove"
  have_proc_cwd && proc=1
  for f in "$gd/index.lock" "$gd"/worktrees/*/index.lock; do
    [ -f "$f" ] || continue
    if [ "$proc" -eq 0 ]; then
      [ -n "$(find "$f" -mmin +10 2>/dev/null)" ] || continue
      if command -v pgrep >/dev/null 2>&1 && ! pgrep -x git >/dev/null 2>&1; then
        [ "$DRY" -eq 1 ] || rm -f "$f"
        echo "$verb stale $f"
      else
        echo "warning: $f is more than 10 minutes old; left in place (a git process may be running, or pgrep is missing)"
      fi
      continue
    fi
    if [ "$f" = "$gd/index.lock" ]; then wt="$MAIN"
    else
      n="${f%/index.lock}"
      wt="$(sed -n '1s|/\.git$||p' "$n/gitdir" 2>/dev/null | tr -d '\r' || true)"
    fi
    if [ -z "$wt" ]; then echo "warning: $f has no readable worktree path; left in place"; continue; fi
    if [ -s "$f" ]; then
      if [ -n "$(find "$f" -mmin +10 2>/dev/null)" ]; then
        echo "warning: $f is not empty and more than 10 minutes old; left in place (a person should look at it)"
      fi
      continue
    fi
    age="$(file_age_s "$f")"
    case "$age" in ''|*[!0-9]*) continue ;; esac
    [ "$age" -gt 60 ] || continue
    if git_cwd_in "$wt"; then
      echo "kept $f: a git process is running in $wt"
      continue
    fi
    [ "$DRY" -eq 1 ] || rm -f "$f"
    echo "$verb stale $f (empty, ${age}s old, no git process in $wt)"
  done
}

need_target() { [ -n "$TARGET" ] || { echo "lanes.sh: no --target and the main worktree is on a detached HEAD" >&2; exit 2; }; }

case "$SUB" in
  create)
    valid_name "$NAME"
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$NAME" && { echo "lanes.sh: branch lane/$NAME already exists" >&2; exit 1; }
    [ -n "$BASE" ] || BASE="$(git -C "$MAIN" rev-parse HEAD)"
    [ -n "$DIR" ] || DIR="$(dirname "$MAIN")/$(basename "$MAIN").lanes/$NAME"
    [ ! -e "$DIR" ] || { echo "lanes.sh: $DIR already exists" >&2; exit 1; }
    mkdir -p "$(dirname "$DIR")"
    # Project hooks off for the checkout: a post-checkout hook that regenerates
    # tracked files (seen 2026-11-15) would leave a new lane dirty before any
    # work, and those edits could be committed by mistake.
    git -c core.hooksPath=/dev/null -C "$MAIN" worktree add -q -b "lane/$NAME" "$DIR" "$BASE"
    DIR="$(cd "$DIR" && pwd)"
    base_sha="$(git -C "$DIR" rev-parse HEAD)"
    lane_id="$NAME.$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
    f="$(lane_id_file "$DIR")" && printf '%s %s\n' "$lane_id" "$base_sha" > "$f" || true
    emit_event lane.opened "lane_id=$lane_id" "area=$(lane_area "$NAME")" "base_sha=$base_sha"
    copy_includes "$DIR"
    if [ "$SETUP" -eq 1 ]; then
      set +e; run_setup "$DIR"; rc=$?; set -e
      if [ "$rc" -ne 0 ]; then
        echo "lanes.sh: lane_setup failed (exit $rc) in $DIR; the lane is kept. Fix the setup and re-run it there, or remove the lane." >&2
        echo "lane=$NAME branch=lane/$NAME setup=failed base=$(git -C "$DIR" rev-parse HEAD) path=$DIR"
        exit 3
      fi
    fi
    if [ "$TASK_ROW" -eq 1 ] && [ -f "$MAIN/TASKS.md" ] && lane_rows_enabled; then
      if ! bash "$HERE/close-tasks.sh" add --file "$MAIN/TASKS.md" --state active            --unless "lane: $NAME —" --text "lane: $NAME — ${BRIEF:-no brief}" >/dev/null; then
        echo "lanes.sh: could not add the TASKS.md row for lane $NAME (the lane was created)" >&2
      fi
    fi
    echo "lane=$NAME branch=lane/$NAME base=$(git -C "$DIR" rev-parse HEAD) path=$DIR"
    ;;
  setup)
    [ -n "$NAME" ] && [ -d "$NAME" ] || { echo "lanes.sh setup: destination directory required" >&2; exit 2; }
    run_setup "$(cd "$NAME" && pwd)"
    ;;
  check)
    [ -n "$NAME" ] && [ -d "$NAME" ] || { echo "lanes.sh check: lane directory required" >&2; exit 2; }
    check_setup "$(cd "$NAME" && pwd)"
    ;;
  copy-includes)
    [ -n "$NAME" ] && [ -d "$NAME" ] || { echo "lanes.sh copy-includes: destination directory required" >&2; exit 2; }
    copy_includes "$(cd "$NAME" && pwd)"
    ;;
  list)
    now="${LANES_NOW:-$(date +%s)}"
    git -C "$MAIN" worktree list --porcelain | awk '
      /^worktree /{p=substr($0,10)} /^branch refs\/heads\/lane\//{print substr($0,24) "\t" p}' |
    while IFS=$'\t' read -r n p; do
      line="$(printf '%s\tlane/%s\t%s' "$n" "$n" "$p")"
      [ -z "$TARGET" ] || line="$line"$'\t'"unlanded=$(unlanded "$n")"
      q="$(quiet_minutes "$n" "$now")"; line="$line"$'\t'"quiet=$q"; held=0
      if m="$(held_marker "$p")" && [ -f "$m" ]; then line="$line"$'\t'"held-until=$(cat "$m")"; held=1; fi
      if [ "$held" -eq 0 ] && [ "$q" != unknown ] && [ "${q%m}" -ge "$STALE_AFTER" ]; then
        line="$line"$'\t'"STALE"
      fi
      printf '%s\n' "$line"
    done
    ;;
  held)
    valid_name "$NAME"
    [ -n "$UNTIL" ] || { echo "lanes.sh held: --until <YYYY-MM-DD|lane> is required" >&2; exit 2; }
    p="$(lane_path "$NAME")"; [ -n "$p" ] || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    case "$UNTIL" in
      [0-9][0-9][0-9][0-9]-[0-1][0-9]-[0-3][0-9]) ;;
      *) UNTIL="${UNTIL#lane/}"
         { [ "$UNTIL" != "$NAME" ] && git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$UNTIL"; } || {
           echo "lanes.sh held: --until must be a YYYY-MM-DD date or another existing lane, got $UNTIL" >&2; exit 2; } ;;
    esac
    m="$(held_marker "$p")"; printf '%s\n' "$UNTIL" > "$m"
    echo "held: lane/$NAME until $UNTIL"
    ;;
  unheld)
    valid_name "$NAME"
    p="$(lane_path "$NAME")"; [ -n "$p" ] || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    m="$(held_marker "$p")"; rm -f "$m"
    echo "unheld: lane/$NAME"
    ;;
  reviewed)
    NAME="${NAME#lane/}"; valid_name "$NAME"
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$NAME" || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    case "$VERDICT" in accept|fix|reject) ;; *) echo "lanes.sh reviewed: --verdict must be accept, fix or reject" >&2; exit 2 ;; esac
    # A sha only: a branch name or HEAD would record whatever is there now, not
    # what the reviewer read.
    case "$SHA" in ''|*[!0-9a-f]*) echo "lanes.sh reviewed: give the commit sha the reviewer read" >&2; exit 2 ;; esac
    [ "${#SHA}" -ge 7 ] || { echo "lanes.sh reviewed: the sha needs at least 7 characters" >&2; exit 2; }
    full="$(git -C "$MAIN" rev-parse --verify --quiet "$SHA^{commit}")" || { echo "lanes.sh reviewed: no commit $SHA" >&2; exit 1; }
    git -C "$MAIN" merge-base --is-ancestor "$full" "refs/heads/lane/$NAME" || { echo "lanes.sh reviewed: $SHA is not on lane/$NAME" >&2; exit 1; }
    mkdir -p "$STATE"
    read_lane_id "$(lane_path "$NAME")" "$NAME"
    printf 'lane/%s\t%s\t%s\t%s\t%s\n' "$NAME" "$full" "$VERDICT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$LANE_ID" >> "$STATE/reviews.tsv"
    # Rows from before ids existed count only for a lane that has none.
    round="$(awk -F'\t' -v b="lane/$NAME" -v id="$LANE_ID" -v n="$NAME" '$1==b && ($5==id || ($5=="" && id==n)){c++} END{print c+0}' "$STATE/reviews.tsv")"
    emit_event review.verdict "lane_id=$LANE_ID" "attempt=$round" "round=$round" "verdict=$VERDICT" "reviewer_model=$REVIEWER_MODEL"
    echo "reviewed: lane/$NAME $full verdict=$VERDICT"
    ;;
  reserve-migration)
    NAME="${NAME#lane/}"; valid_name "$NAME"; need_target
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$NAME" || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    [ -n "$DIR" ] || DIR="$(configured_migrations_dir)"
    DIR="${DIR#./}"; DIR="${DIR%/}"
    case "$DIR" in ''|/*|*..*) echo "lanes.sh reserve-migration: give --dir (relative to the repo root) or set pipeline.parallel.migrations_dir" >&2; exit 2 ;; esac
    lock_reservations
    names="$(git -C "$MAIN" -c core.quotePath=false ls-tree --name-only "refs/heads/$TARGET" -- "$DIR/")"
    # A mistyped folder would otherwise hand out number 1.
    [ -n "$names" ] || { echo "lanes.sh reserve-migration: no folder $DIR on $TARGET" >&2; exit 1; }
    max=0; width=4; found=0
    while IFS= read -r f; do
      f="${f##*/}"
      [[ "$f" =~ ^([0-9]+)[._-] ]] || continue
      num="${BASH_REMATCH[1]}"
      if [ "$found" -eq 0 ] || [ "$((10#$num))" -gt "$max" ]; then max="$((10#$num))"; width="${#num}"; found=1; fi
    done <<<"$names"
    if [ -f "$RESERVATIONS" ]; then
      while IFS=$'\t' read -r _lane num rdir _ts; do
        [ "$rdir" = "$DIR" ] || continue
        if [ "$((10#$num))" -gt "$max" ]; then max="$((10#$num))"; width="${#num}"; fi
      done < "$RESERVATIONS"
    fi
    next="$(printf '%0*d' "$width" "$((max + 1))")"
    printf '%s\t%s\t%s\t%s\n' "$NAME" "$next" "$DIR" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$RESERVATIONS"
    echo "reserved: $next lane=$NAME dir=$DIR"
    ;;
  release-migration)
    # No lane-exists check: a reservation can outlive a branch deleted by hand.
    NAME="${NAME#lane/}"; valid_name "$NAME"
    case "$NUMBER" in *[!0-9]*) echo "lanes.sh release-migration: --number must be digits" >&2; exit 2 ;; esac
    lock_reservations
    out="$(drop_reservations "$NAME" "$NUMBER")"
    [ -n "$out" ] || { echo "lanes.sh release-migration: lane/$NAME holds no such reservation" >&2; exit 1; }
    printf '%s\n' "$out"
    ;;
  sync)
    valid_name "$NAME"; need_target
    p="$(lane_path "$NAME")"; [ -n "$p" ] || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    if ! git -C "$p" diff --quiet || ! git -C "$p" diff --cached --quiet; then
      echo "lanes.sh: lane $NAME has uncommitted edits; commit them before sync" >&2; exit 1
    fi
    if git -c core.hooksPath=/dev/null -C "$p" rebase -q "$TARGET" >/dev/null 2>&1; then
      echo "synced: lane/$NAME onto $TARGET"
    else
      files="$(git -C "$p" diff --name-only --diff-filter=U)"
      git -C "$p" rebase --abort >/dev/null 2>&1 || true
      echo "CONFLICT: lane/$NAME does not rebase cleanly onto $TARGET; rebase aborted, nothing changed"
      printf '%s\n' "$files" | sed '/^$/d; s/^/  conflict: /'
      echo "Hand this back to the lane's owner (or the orchestrator). Do not auto-resolve."
      exit 2
    fi
    ;;
  verify)
    valid_name "$NAME"
    [ "${#OWNED[@]}" -gt 0 ] || { echo "lanes.sh verify: --owned <glob>... is required" >&2; exit 2; }
    [ -n "$BASE" ] || need_target
    git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$NAME" || { echo "lanes.sh: no lane named $NAME" >&2; exit 1; }
    # Capture first: a process substitution would swallow a git failure (bad
    # --base, no common ancestor) and report "in scope" -- failing open.
    files="$(lane_changed "$NAME")" || { echo "lanes.sh verify: cannot diff lane/$NAME against its base; nothing was verified" >&2; exit 2; }
    stray=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      ok=0
      for g in "${OWNED[@]}"; do
        # shellcheck disable=SC2254  # the glob is the point; `*` also crosses `/`
        case "$f" in $g) ok=1; break ;; esac
      done
      [ "$ok" -eq 1 ] || stray="$stray$f"$'\n'
    done <<<"$files"
    if [ -n "$stray" ]; then
      echo "OUT OF SCOPE: lane/$NAME changed paths outside its owned globs (${OWNED[*]}):"
      printf '%s' "$stray" | sed 's/^/  /'
      tests_changed "$NAME"
      exit 1
    fi
    echo "in scope: lane/$NAME touches only its owned paths"
    tests_changed "$NAME"
    ;;
  remove)
    valid_name "$NAME"
    p="$(lane_path "$NAME")"
    if [ "$FORCE" -ne 1 ]; then
      need_target
      n="$(unlanded "$NAME")"
      if [ "$n" -ne 0 ]; then
        if BASE="" content_landed "$NAME"; then
          echo "lanes.sh: lane/$NAME's commits differ from $TARGET's, but every path it changed already matches $TARGET (landed combined or rebased); treating as landed"
        else
          echo "lanes.sh: lane/$NAME has $n commit(s) not on $TARGET; land them or pass --force" >&2; exit 1
        fi
      fi
      if [ -n "$p" ] && [ -n "$(git -C "$p" status --porcelain)" ]; then
        echo "lanes.sh: lane $NAME has uncommitted or untracked files; pass --force to discard them" >&2; exit 1
      fi
    fi
    existed=0
    if [ -n "$p" ] || git -C "$MAIN" show-ref --verify --quiet "refs/heads/lane/$NAME"; then existed=1; fi
    read_lane_id "$p" "$NAME"  # before the git dir goes
    # Locked before anything is removed: a busy lock leaves the lane whole.
    locked=0
    if [ -f "$RESERVATIONS" ]; then lock_reservations; locked=1; fi
    if [ -n "$p" ]; then
      if [ "$FORCE" -eq 1 ]; then git -C "$MAIN" worktree remove --force "$p"; else git -C "$MAIN" worktree remove "$p"; fi
    fi
    git -C "$MAIN" worktree prune
    git -C "$MAIN" branch -q -D "lane/$NAME" 2>/dev/null || true
    if [ "$existed" -eq 1 ]; then
      forced=false; [ "$FORCE" -ne 1 ] || forced=true
      emit_event lane.closed "lane_id=$LANE_ID" "area=$(lane_area "$NAME")" "base_sha=$LANE_BASE" "forced=$forced"
    fi
    [ "$locked" -eq 0 ] || drop_reservations "$NAME" ""
    echo "removed: lane/$NAME"
    ;;
  sweep-locks)
    sweep_locks
    ;;
  doctor)
    set +e; doctor_main; set -e
    echo "doctor-complete: fail=$DOCTOR_FAIL warn=$DOCTOR_WARN"
    [ "$DOCTOR_FAIL" -eq 0 ] || exit 1
    ;;
  -h|--help) usage ;;
  *) echo "lanes.sh: unknown subcommand $SUB" >&2; usage ;;
esac
