#!/usr/bin/env bash
# test-parallel.sh — regression harness for the parallel-orchestration CLIs:
# scripts/lease.sh, scripts/lanes.sh, scripts/merge-queue.sh, scripts/runner.sh.
#
# Same shape as scripts/ci/test-hooks.sh (which calls this file at its end):
# set -euo pipefail, throwaway repos under /tmp, "[ok] <case>" per pass, exit 1
# on the first failure. Nothing here touches the network or a real `claude`:
# runner.sh is driven through a fake binary ($RUNNER_CLAUDE_BIN) that prints
# the JSON shape `claude -p --output-format json` was measured to print on
# 2026-11-15 (session_id, usage.iterations[], permission_denials, result).
#
# Usage: bash scripts/ci/test-parallel.sh
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
LEASE="$PLUGIN_ROOT/scripts/lease.sh"
LANES="$PLUGIN_ROOT/scripts/lanes.sh"
MQ="$PLUGIN_ROOT/scripts/merge-queue.sh"
RUNNER="$PLUGIN_ROOT/scripts/runner.sh"
ROOT_TMP="/tmp/test-parallel-$$"

cleanup() { [ -n "${KEEP_TMP:-}" ] || rm -rf "$ROOT_TMP" || true; }
trap cleanup EXIT
rm -rf "$ROOT_TMP"; mkdir -p "$ROOT_TMP"

CASE=""
fail() { echo "[FAIL] $CASE: $1" >&2; exit 1; }
ok() { echo "[ok] $CASE"; }
assert_match() { printf '%s' "$1" | grep -q -- "$2" || fail "expected output to contain '$2', got: $1"; ok; }
expect_rc() { [ "$1" -eq "$2" ] || fail "expected exit $2, got $1 (output: ${3:-})"; }
assert_rc() { [ "$1" -eq "$2" ] || fail "expected exit $2, got $1 (output: ${3:-})"; ok; }

# run <cmd...>: capture stdout+stderr in OUT and exit code in RC without set -e.
run() { set +e; OUT="$("$@" 2>&1)"; RC=$?; set -e; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# A repo on branch main with one tracked file and a passing test script.
new_repo() {
  local d="$ROOT_TMP/$1"
  mkdir -p "$d"
  git -C "$d" init -q -b main
  printf 'one\n' > "$d/a.txt"
  printf '#!/bin/sh\ntest ! -e FAIL\n' > "$d/test.sh"
  printf '.claude/\n' > "$d/.gitignore"
  git -C "$d" add -A && git -C "$d" commit -q -m init
  printf '%s' "$d"
}

# ── lease.sh ────────────────────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-lease"

CASE="lease: acquire a free resource"
run bash "$LEASE" acquire db --holder alice --ttl 60
assert_rc "$RC" 0 "$OUT"

CASE="lease: a second holder is refused and told who holds it"
run bash "$LEASE" acquire db --holder bob
[ "$RC" -eq 1 ] || fail "expected exit 1, got $RC"
assert_match "$OUT" 'held: db by alice'

CASE="lease: all-or-nothing -- a blocked set takes nothing"
run bash "$LEASE" acquire port-8080 db --holder bob
[ "$RC" -eq 1 ] || fail "expected exit 1"
if bash "$LEASE" list | grep -q 'port-8080'; then fail "port-8080 was taken despite db being blocked"; fi
ok

CASE="lease: same holder re-acquiring renews"
run bash "$LEASE" acquire db --holder alice --ttl 120
assert_rc "$RC" 0 "$OUT"

CASE="lease: renew by another holder is refused"
run bash "$LEASE" renew db --holder bob
assert_rc "$RC" 1 "$OUT"

CASE="lease: an expired lease is free again and sweep reports it"
now=$(( $(date +%s) + 1000 ))
run env LEASE_NOW="$now" bash "$LEASE" sweep
printf '%s' "$OUT" | grep -q -- 'expired: db by alice' || fail "missing expired: db by alice"
run env LEASE_NOW="$now" bash "$LEASE" acquire db --holder bob --ttl 60
assert_rc "$RC" 0 "$OUT"

CASE="lease: release by a non-holder is refused; by the holder succeeds"
run env LEASE_NOW="$now" bash "$LEASE" release db --holder alice
[ "$RC" -eq 1 ] || fail "non-holder release should fail"
run env LEASE_NOW="$now" bash "$LEASE" release db --holder bob
assert_rc "$RC" 0 "$OUT"

CASE="lease: missing --holder is a usage error"
run env -u LEASE_HOLDER bash "$LEASE" acquire db
assert_rc "$RC" 2 "$OUT"

# ── lanes.sh ────────────────────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-lanes"
R="$(new_repo lanes)"
printf 'SECRET=x\n' > "$R/.env"
mkdir -p "$R/deps/sub" && printf 'dep\n' > "$R/deps/sub/lib.txt"
printf '# lane seed\n.env\ndeps/\n../outside\n' > "$R/.worktreeinclude"
git -C "$R" add .worktreeinclude && git -C "$R" commit -q -m include

CASE="lanes: create makes a worktree + branch and copies .worktreeinclude"
run bash -c "cd '$R' && bash '$LANES' create ui"
expect_rc "$RC" 0 "$OUT"
LP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
[ -f "$LP/.env" ] || fail ".env not copied into the lane"
[ -f "$LP/deps/sub/lib.txt" ] || fail "deps/ not copied into the lane"
printf '%s' "$OUT" | grep -q 'skipping unsafe' || fail "a '..' entry was not refused"
[ "$(git -C "$LP" symbolic-ref --short HEAD)" = "lane/ui" ] || fail "lane is not on lane/ui"

CASE="lanes: list shows the lane"
run bash -c "cd '$R' && bash '$LANES' list"
assert_match "$OUT" 'lane/ui'

CASE="lanes: remove refuses a lane with unlanded commits"
printf 'lane work\n' > "$LP/b.txt"; git -C "$LP" add b.txt; git -C "$LP" commit -q -m "lane work"
run bash -c "cd '$R' && bash '$LANES' remove ui"
[ "$RC" -eq 1 ] || fail "expected refusal, got $RC: $OUT"
assert_match "$OUT" 'not on main'

CASE="lanes: sync reports conflicting files and aborts the rebase"
printf 'main side\n' > "$R/b.txt"; git -C "$R" add b.txt; git -C "$R" commit -q -m "main b"
run bash -c "cd '$R' && bash '$LANES' sync ui"
[ "$RC" -eq 2 ] || fail "expected exit 2, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'conflict: b.txt' || fail "conflict file not named: $OUT"
[ ! -d "$(git -C "$LP" rev-parse --git-path rebase-merge)" ] || fail "rebase left in progress"
ok

CASE="lanes: remove --force discards the lane"
run bash -c "cd '$R' && bash '$LANES' remove ui --force"
expect_rc "$RC" 0 "$OUT"
[ ! -d "$LP" ] || fail "worktree dir still present"
git -C "$R" show-ref --verify --quiet refs/heads/lane/ui && fail "branch still present"
ok

CASE="lanes: create prints the base sha (the main worktree's HEAD)"
run bash -c "cd '$R' && bash '$LANES' create based --no-setup"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q "base=$(git -C "$R" rev-parse HEAD) " || fail "base sha not printed: $OUT"
bash -c "cd '$R' && bash '$LANES' remove based --force" >/dev/null
ok

CASE="lanes: pipeline.parallel.lane_setup runs in the new worktree's root"
mkdir -p "$R/.claude"
printf '{"pipeline": {"parallel": {"lane_setup": "pwd > setup-ran.txt"}}}\n' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' create setup1"
expect_rc "$RC" 0 "$OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
[ "$(cat "$SP/setup-ran.txt" 2>/dev/null)" = "$SP" ] || fail "setup did not run in the lane root: $OUT"
bash -c "cd '$R' && bash '$LANES' remove setup1 --force" >/dev/null
ok

CASE="lanes: --no-setup skips lane_setup"
run bash -c "cd '$R' && bash '$LANES' create setup2 --no-setup"
expect_rc "$RC" 0 "$OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
[ ! -e "$SP/setup-ran.txt" ] || fail "setup ran despite --no-setup"
bash -c "cd '$R' && bash '$LANES' remove setup2 --force" >/dev/null
ok

CASE="lanes: a failing lane_setup exits 3 and keeps the lane"
printf '{"pipeline": {"parallel": {"lane_setup": "exit 7"}}}\n' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' create setup3"
expect_rc "$RC" 3 "$OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
[ -d "$SP" ] || fail "lane removed after a failed setup"
bash -c "cd '$R' && bash '$LANES' remove setup3 --force" >/dev/null
rm -f "$R/.claude/project.json"
ok

CASE="lanes: a half-finished npm install fails setup (after the retry) and check reports it"
printf '{}\n' > "$R/package-lock.json"; git -C "$R" add package-lock.json; git -C "$R" commit -q -m lock
printf '{"pipeline": {"parallel": {"lane_setup": "mkdir -p node_modules/leftpad"}}}\n' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' create npm1"
expect_rc "$RC" 3 "$OUT"
printf '%s' "$OUT" | grep -q 'npm install incomplete' || fail "half install not named: $OUT"
printf '%s' "$OUT" | grep -q 'attempt 2 of 2' || fail "no retry: $OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
run bash -c "cd '$R' && bash '$LANES' check '$SP'"
expect_rc "$RC" 3 "$OUT"
assert_match "$OUT" 'setup incomplete'

CASE="lanes: a complete npm install passes setup and check"
printf '{"pipeline": {"parallel": {"lane_setup": "mkdir -p node_modules && touch node_modules/.package-lock.json"}}}\n' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' setup '$SP'"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$R' && bash '$LANES' check '$SP'"
assert_rc "$RC" 0 "$OUT"

CASE="lanes: check reports a lane set up under a lane_setup that has since changed"
printf '{"pipeline": {"parallel": {"lane_setup": "mkdir -p node_modules && touch node_modules/.package-lock.json && true"}}}
' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' check '$SP'"
expect_rc "$RC" 3 "$OUT"
assert_match "$OUT" 'lane_setup changed'
bash -c "cd '$R' && bash '$LANES' remove npm1 --force" >/dev/null

CASE="lanes: a setup that fails once is retried and the lane comes up complete"
CNT="$ROOT_TMP/setup-count"; rm -f "$CNT"
printf '{"pipeline": {"parallel": {"lane_setup": "echo x >> %s; test $(wc -l < %s) -ge 2"}}}\n' "$CNT" "$CNT" > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' create retry1"
expect_rc "$RC" 0 "$OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
run bash -c "cd '$R' && bash '$LANES' check '$SP'"
expect_rc "$RC" 0 "$OUT"
bash -c "cd '$R' && bash '$LANES' remove retry1 --force" >/dev/null

CASE="lanes: an interrupted setup (no completion marker) is caught by check"
printf '{"pipeline": {"parallel": {"lane_setup": "true"}}}\n' > "$R/.claude/project.json"
run bash -c "cd '$R' && bash '$LANES' create killed1 --no-setup"
expect_rc "$RC" 0 "$OUT"
SP="$(printf '%s' "$OUT" | sed -n 's/.*path=//p')"
run bash -c "cd '$R' && bash '$LANES' check '$SP'"
expect_rc "$RC" 3 "$OUT"
printf '%s' "$OUT" | grep -q 'never finished' || fail "missing marker not reported: $OUT"
bash -c "cd '$R' && bash '$LANES' remove killed1 --force" >/dev/null
git -C "$R" rm -q package-lock.json && git -C "$R" commit -q -m "drop lock"
rm -f "$R/.claude/project.json"
ok

# ── merge-queue.sh ──────────────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-mq"
M="$(new_repo mq)"
lane_commit() {  # lane_commit <lane-path> <file> <content>
  printf '%s\n' "$3" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -q -m "edit $2"
}

CASE="merge-queue: clean lane lands by fast-forward, main worktree follows"
L1="$(cd "$M" && bash "$LANES" create one | sed -n 's/.*path=//p')"
lane_commit "$L1" c.txt c
printf 'unrelated main\n' > "$M/d.txt"; git -C "$M" add d.txt; git -C "$M" commit -q -m "main d"
run bash -c "cd '$M' && bash '$MQ' land lane/one --test-cmd 'sh test.sh'"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'LANDED' || fail "no LANDED line: $OUT"
[ -f "$M/c.txt" ] || fail "main worktree files were not moved forward"
[ -z "$(git -C "$M" status --porcelain --untracked-files=no)" ] || fail "main worktree shows changes after landing: $(git -C "$M" status --short)"
git -C "$M" log --format=%s -1 | grep -q 'edit c.txt' || fail "main tip is not the lane commit"
printf '%s' "$OUT" | grep -qi 'push' && ! printf '%s' "$OUT" | grep -q 'Not pushed' && fail "unexpected push wording"
ok

CASE="merge-queue: a landed (rebased) lane counts as landed for lanes.sh remove"
run bash -c "cd '$M' && bash '$LANES' remove one"
assert_rc "$RC" 0 "$OUT"

CASE="merge-queue: failing tests refuse and leave main untouched"
L2="$(cd "$M" && bash "$LANES" create two | sed -n 's/.*path=//p')"
lane_commit "$L2" FAIL boom
before="$(git -C "$M" rev-parse main)"
run bash -c "cd '$M' && bash '$MQ' land lane/two --test-cmd 'sh test.sh'"
[ "$RC" -eq 4 ] || fail "expected exit 4, got $RC: $OUT"
[ "$(git -C "$M" rev-parse main)" = "$before" ] || fail "main moved on a red suite"
ok

CASE="merge-queue: no test command configured is refused, not passed"
run bash -c "cd '$M' && bash '$MQ' land lane/two"
assert_rc "$RC" 4 "$OUT"

CASE="merge-queue: a conflict is refused with the files named, never resolved"
L3="$(cd "$M" && bash "$LANES" create three | sed -n 's/.*path=//p')"
lane_commit "$L3" a.txt "lane version"
printf 'main version\n' > "$M/a.txt"; git -C "$M" commit -q -am "main a"
before="$(git -C "$M" rev-parse main)"
run bash -c "cd '$M' && bash '$MQ' land lane/three --test-cmd 'sh test.sh'"
[ "$RC" -eq 2 ] || fail "expected exit 2, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'conflict: a.txt' || fail "conflict file not named: $OUT"
[ "$(git -C "$M" rev-parse main)" = "$before" ] || fail "main moved on a conflict"
[ "$(cat "$L3/a.txt")" = "lane version" ] || fail "lane files were touched"
[ "$(git -C "$M" worktree list | wc -l)" -eq 3 ] || fail "temp worktree left behind: $(git -C "$M" worktree list)"
ok

CASE="merge-queue: target moved during the test run -> CAS refuses, nothing lands"
L4="$(cd "$M" && bash "$LANES" create four | sed -n 's/.*path=//p')"
lane_commit "$L4" e.txt e
# The test command itself advances main, as a second lander would.
mover="git -C '$M' commit -q --allow-empty -m 'someone else landed'; sh test.sh"
run bash -c "cd '$M' && bash '$MQ' land lane/four --test-cmd \"$mover\""
[ "$RC" -eq 5 ] || fail "expected exit 5, got $RC: $OUT"
git -C "$M" log --format=%s -1 | grep -q 'someone else landed' || fail "the other landing was overwritten"
[ ! -f "$M/e.txt" ] || fail "lane four's file reached main"
ok

CASE="merge-queue: re-running after target moved lands on the new tip"
run bash -c "cd '$M' && bash '$MQ' land lane/four --test-cmd 'sh test.sh'"
assert_rc "$RC" 0 "$OUT"

CASE="merge-queue: unrelated dirty, staged and untracked files in main do not block, and are untouched"
L5="$(cd "$M" && bash "$LANES" create five | sed -n 's/.*path=//p')"
lane_commit "$L5" f.txt f
printf 'dirty edit\n' > "$M/d.txt"                       # modified, tracked, unrelated
printf 'staged edit\n' > "$M/test2.txt"; git -C "$M" add test2.txt   # staged new file
printf 'scratch\n' > "$M/notes.tmp"                       # untracked
run bash -c "cd '$M' && bash '$MQ' land lane/five --test-cmd 'sh test.sh'"
expect_rc "$RC" 0 "$OUT"
[ "$(cat "$M/f.txt")" = "f" ] || fail "lane file not moved forward in main"
[ "$(cat "$M/d.txt")" = "dirty edit" ] || fail "unrelated dirty file was touched"
[ "$(cat "$M/notes.tmp")" = "scratch" ] || fail "untracked file was touched"
git -C "$M" diff --cached --name-only | grep -qx test2.txt || fail "staged unrelated file lost its staging"
git -C "$M" diff --name-only | grep -qx d.txt || fail "d.txt no longer shows as modified"
git -C "$M" diff --name-only | grep -qx f.txt && fail "f.txt shows as modified after landing"
git -C "$M" diff --cached --name-only | grep -qx f.txt && fail "f.txt shows as staged after landing"
bash -c "cd '$M' && bash '$LANES' remove five" >/dev/null
ok

CASE="merge-queue: a dirty file in main on a lane path is refused (exit 6), nothing moves"
L6="$(cd "$M" && bash "$LANES" create six | sed -n 's/.*path=//p')"
lane_commit "$L6" d.txt "lane d"
before="$(git -C "$M" rev-parse main)"
run bash -c "cd '$M' && bash '$MQ' land lane/six --test-cmd 'sh test.sh'"
[ "$RC" -eq 6 ] || fail "expected exit 6, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'dirty: d.txt' || fail "overlapping path not named: $OUT"
[ "$(git -C "$M" rev-parse main)" = "$before" ] || fail "main moved despite the overlap"
[ "$(cat "$M/d.txt")" = "dirty edit" ] || fail "the dirty file was overwritten"
ok

CASE="merge-queue: an untracked file in main where the lane adds a file is refused (exit 6)"
L7="$(cd "$M" && bash "$LANES" create seven | sed -n 's/.*path=//p')"
lane_commit "$L7" notes.tmp "lane notes"
run bash -c "cd '$M' && bash '$MQ' land lane/seven --test-cmd 'sh test.sh'"
[ "$RC" -eq 6 ] || fail "expected exit 6, got $RC: $OUT"
[ "$(cat "$M/notes.tmp")" = "scratch" ] || fail "the untracked file was overwritten"
ok

CASE="merge-queue: main dirtied on a lane path during the test run -> refused before the swap"
git -C "$M" checkout -q -- d.txt; git -C "$M" reset -q test2.txt; rm -f "$M/test2.txt" "$M/notes.tmp"
before="$(git -C "$M" rev-parse main)"
dirtier="printf 'late edit\\n' > '$M/d.txt'; sh test.sh"
run bash -c "cd '$M' && bash '$MQ' land lane/six --test-cmd \"$dirtier\""
[ "$RC" -eq 6 ] || fail "expected exit 6, got $RC: $OUT"
[ "$(git -C "$M" rev-parse main)" = "$before" ] || fail "main moved after a late overlap"
[ "$(cat "$M/d.txt")" = "late edit" ] || fail "the late edit was overwritten"
git -C "$M" checkout -q -- d.txt
ok

CASE="merge-queue: pipeline.parallel.lane_setup runs in the clean checkout before the tests"
mkdir -p "$M/.claude"
printf '{"pipeline": {"parallel": {"lane_setup": "touch SETUP_DONE"}}}\n' > "$M/.claude/project.json"
run bash -c "cd '$M' && bash '$MQ' land lane/seven --dry-run --test-cmd 'test -e SETUP_DONE'"
assert_rc "$RC" 0 "$OUT"

CASE="merge-queue: a failing lane_setup refuses to land (exit 4)"
printf '{"pipeline": {"parallel": {"lane_setup": "exit 9"}}}\n' > "$M/.claude/project.json"
run bash -c "cd '$M' && bash '$MQ' land lane/seven --test-cmd 'sh test.sh'"
[ "$RC" -eq 4 ] || fail "expected exit 4, got $RC: $OUT"
rm -f "$M/.claude/project.json"
assert_match "$OUT" 'SETUP FAILED'

CASE="merge-queue: a busy queue refuses a second caller"
PARALLEL_STATE_DIR="$PARALLEL_STATE_DIR" bash "$LEASE" acquire merge-queue --holder other --ttl 60 >/dev/null
run bash -c "cd '$M' && bash '$MQ' land lane/two --test-cmd true"
expect_rc "$RC" 3 "$OUT"
bash "$LEASE" release merge-queue --holder other >/dev/null
ok

CASE="merge-queue: test.unit from .claude/project.json is used when no flag"
mkdir -p "$M/.claude"
printf '{"test": {"unit": "sh test.sh"}}\n' > "$M/.claude/project.json"
run bash -c "cd '$M' && bash '$MQ' land lane/two --dry-run"
[ "$RC" -eq 4 ] || fail "expected the configured suite to run and fail (exit 4), got $RC: $OUT"
assert_match "$OUT" 'sh test.sh'

CASE="merge-queue: a project post-checkout hook that rewrites a tracked file does not break the clean checkout"
# Seen 2026-11-15: a repo hook regenerated a tracked progress file on every
# checkout, so the queue's "clean" copy was dirty and git refused the rebase.
HK="$ROOT_TMP/hooks-mq"; mkdir -p "$HK"
printf '#!/bin/sh\necho regenerated >> "$(git rev-parse --show-toplevel)/c.txt"\n' > "$HK/post-checkout"; chmod +x "$HK/post-checkout"
git -C "$M" config core.hooksPath "$HK"
L7="$(cd "$M" && bash "$LANES" create hookcase | sed -n 's/.*path=//p')"
git -C "$L7" checkout -q -- . 2>/dev/null || true
lane_commit "$L7" g.txt g
printf 'main g-side\n' > "$M/h.txt"; git -C "$M" add h.txt; git -c core.hooksPath=/dev/null -C "$M" commit -q -m "main h"
run bash -c "cd '$M' && bash '$MQ' land lane/hookcase --test-cmd 'sh test.sh'"
git -C "$M" config --unset core.hooksPath
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'LANDED' || fail "no LANDED line: $OUT"
ok

CASE="merge-queue: every verdict is logged"
run bash "$MQ" log 20
printf '%s' "$OUT" | grep -q '"result":"conflict"' || fail "conflict verdict missing"
assert_match "$OUT" '"result":"target-moved"'

CASE="merge-queue: a piped refusal still leaves its exit code in the verdict file"
run bash -c "cd '$M' && bash '$MQ' land lane/two --test-cmd 'sh test.sh' | tail -1"
expect_rc "$RC" 0 "$OUT"   # the pipe hides the 4 ...
grep -q '"exit": 4' "$PARALLEL_STATE_DIR/merge-queue.verdict.json" || fail "verdict file lacks exit 4: $(cat "$PARALLEL_STATE_DIR/merge-queue.verdict.json" 2>/dev/null)"
grep -q '"result": "tests-failed"' "$PARALLEL_STATE_DIR/merge-queue.verdict.json" || fail "verdict file lacks the result"
ok

CASE="merge-queue: --verdict-file writes there; a busy queue records busy/3"
PARALLEL_STATE_DIR="$PARALLEL_STATE_DIR" bash "$LEASE" acquire merge-queue --holder other --ttl 60 >/dev/null
run bash -c "cd '$M' && bash '$MQ' land lane/two --test-cmd true --verdict-file '$ROOT_TMP/vf.json'"
bash "$LEASE" release merge-queue --holder other >/dev/null
expect_rc "$RC" 3 "$OUT"
grep -q '"exit": 3' "$ROOT_TMP/vf.json" || fail "verdict file lacks exit 3: $(cat "$ROOT_TMP/vf.json" 2>/dev/null)"
grep -q '"result": "busy"' "$ROOT_TMP/vf.json" || fail "verdict file lacks result busy"
ok

# ── merge-queue.sh: gate logging, override warning, multi-branch land ────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-mq2"
N="$(new_repo mq2)"
printf 'old\n' > "$N/x.txt"; printf 'old\n' > "$N/y.txt"
printf '#!/bin/sh\ntest "$(cat x.txt)" = "$(cat y.txt)"\n' > "$N/pin.sh"
git -C "$N" add -A; git -C "$N" commit -q -m "pinned pair"
mkdir -p "$N/.claude"
printf '{"pipeline": {"parallel": {"gate_command": "sh pin.sh"}}}\n' > "$N/.claude/project.json"
LX="$(cd "$N" && bash "$LANES" create x | sed -n 's/.*path=//p')"
LY="$(cd "$N" && bash "$LANES" create y | sed -n 's/.*path=//p')"
lane_commit "$LX" x.txt new
lane_commit "$LY" y.txt new

CASE="merge-queue: a configured gate is logged as test_cmd, override false"
run bash -c "cd '$N' && bash '$MQ' land lane/x --dry-run"
[ "$RC" -eq 4 ] || fail "x alone should fail the pinned gate (exit 4), got $RC: $OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd":"sh pin.sh"' || fail "test_cmd not logged: $(tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl")"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd_override":false' || fail "override flag wrong"
printf '%s' "$OUT" | grep -q WARNING && fail "warned without an override"
ok

CASE="merge-queue: --test-cmd over a configured gate warns and logs test_cmd_override:true"
run bash -c "cd '$N' && bash '$MQ' land lane/x --dry-run --test-cmd true"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'WARNING: --test-cmd overrides the configured gate (sh pin.sh)' || fail "no override warning: $OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd":"true"' || fail "overriding command not logged"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd_override":true' || fail "override not recorded"
ok

CASE="merge-queue: --test-cmd with no configured gate does not warn"
NG="$(new_repo mq3)"
LG="$(cd "$NG" && bash "$LANES" create g | sed -n 's/.*path=//p')"
lane_commit "$LG" g.txt g
run bash -c "cd '$NG' && bash '$MQ' land lane/g --dry-run --test-cmd true"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q WARNING && fail "warned although no gate is configured: $OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd_override":false' || fail "override flagged without a configured gate"
ok

CASE="merge-queue: two interdependent lanes each fail the gate alone, and land together in one call"
run bash -c "cd '$N' && bash '$MQ' land lane/y --dry-run"
[ "$RC" -eq 4 ] || fail "y alone should fail (exit 4), got $RC: $OUT"
before="$(git -C "$N" rev-parse main)"
run bash -c "cd '$N' && bash '$MQ' land lane/x lane/y"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'LANDED: lane/x lane/y -> main' || fail "no combined LANDED line: $OUT"
[ "$(git -C "$N" rev-list --count "$before..main")" -eq 2 ] || fail "expected both lane commits on main"
[ "$(cat "$N/x.txt")" = new ] && [ "$(cat "$N/y.txt")" = new ] || fail "main worktree not moved forward"
[ "$(grep -c '"result":"landed"' "$PARALLEL_STATE_DIR/merge-queue.jsonl")" -eq 1 ] || fail "expected exactly one landed verdict"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"branch":"lane/x lane/y"' || fail "verdict does not name both branches"
ok

CASE="merge-queue: a multi-branch land is all or none -- a failing gate moves nothing"
LP1="$(cd "$N" && bash "$LANES" create p1 | sed -n 's/.*path=//p')"
LP2="$(cd "$N" && bash "$LANES" create p2 | sed -n 's/.*path=//p')"
lane_commit "$LP1" p1.txt one
lane_commit "$LP2" y.txt broken
before="$(git -C "$N" rev-parse main)"
run bash -c "cd '$N' && bash '$MQ' land lane/p1 lane/p2"
[ "$RC" -eq 4 ] || fail "expected exit 4, got $RC: $OUT"
[ "$(git -C "$N" rev-parse main)" = "$before" ] || fail "main moved although the combined gate failed"
[ ! -f "$N/p1.txt" ] || fail "the first lane landed alone"
ok

CASE="merge-queue: a multi-branch land that conflicts between lanes exits 2 and moves nothing"
lane_commit "$LP1" y.txt "p1 version"
run bash -c "cd '$N' && bash '$MQ' land lane/p1 lane/p2 --test-cmd true"
[ "$RC" -eq 2 ] || fail "expected exit 2, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'conflict: y.txt' || fail "conflict file not named: $OUT"
[ "$(git -C "$N" rev-parse main)" = "$before" ] || fail "main moved on a conflict"
[ "$(git -C "$N" worktree list | wc -l)" -eq 5 ] || fail "temp worktree left behind: $(git -C "$N" worktree list)"
ok

CASE="merge-queue: a single branch still lands as before (exit 0, one branch in the verdict)"
run bash -c "cd '$N' && bash '$MQ' land lane/p1 --test-cmd true"
expect_rc "$RC" 0 "$OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"branch":"lane/p1"' || fail "single-branch verdict changed"
ok

CASE="merge-queue: --test-cmd identical to the configured gate does not warn or flag an override"
run bash -c "cd '$N' && bash '$MQ' land lane/p1 --dry-run --test-cmd 'sh pin.sh'"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q WARNING && fail "warned although the command equals the gate: $OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"test_cmd_override":false' || fail "override flagged for an identical command"
ok

CASE="merge-queue: a test_cmd with quote, backslash, tab and newline is logged as valid JSON and round-trips exactly"
PYB="$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)"
WEIRD=$'true # q"uote back\\slash\ttab\nexit 0'
run bash -c 'cd "$1" && shift && bash "$@"' _ "$NG" "$MQ" land lane/g --dry-run --test-cmd "$WEIRD"
expect_rc "$RC" 0 "$OUT"
LASTLINE="$(tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl")"
GOT="$(printf '%s' "$LASTLINE" | "$PYB" -c 'import json,sys; sys.stdout.buffer.write(json.loads(sys.stdin.read())["test_cmd"].encode())')" || fail "log line is not valid JSON: $LASTLINE"
[ "$GOT" = "$WEIRD" ] || fail "test_cmd did not round-trip: got [$GOT]"
ok

# ── lanes.sh remove: content landed combined; verify: scope check ────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-lanes2"
CASE="lanes: remove accepts a lane whose content landed combined with other changes"
LS="$(cd "$N" && bash "$LANES" create s | sed -n 's/.*path=//p')"
lane_commit "$LS" s.txt s
printf 's\n' > "$N/s.txt"; printf 'other\n' > "$N/t.txt"; git -C "$N" add s.txt t.txt; git -C "$N" commit -q -m "s and t together"
[ "$(git -C "$N" cherry main lane/s | grep -c '^+')" -eq 1 ] || fail "setup: cherry should still list the lane commit"
run bash -c "cd '$N' && bash '$LANES' remove s"
expect_rc "$RC" 0 "$OUT"
git -C "$N" show-ref --verify --quiet refs/heads/lane/s && fail "branch still present (output: $OUT; branches: $(git -C "$N" branch --list 'lane/*' | tr '\n' ' '))"
ok

CASE="lanes: remove still refuses when the lane's content is not on the target"
LU="$(cd "$N" && bash "$LANES" create u | sed -n 's/.*path=//p')"
lane_commit "$LU" u.txt mine
printf 'theirs\n' > "$N/u.txt"; git -C "$N" add u.txt; git -C "$N" commit -q -m "u differently"
run bash -c "cd '$N' && bash '$LANES' remove u"
[ "$RC" -eq 1 ] || fail "expected refusal (exit 1), got $RC: $OUT"
assert_match "$OUT" 'not on main'

CASE="lanes: verify passes when the lane stays inside its owned globs"
LV="$(cd "$N" && bash "$LANES" create v | sed -n 's/.*path=//p')"
mkdir -p "$LV/src/deep" "$LV/docs"
printf 'a\n' > "$LV/src/deep/a.txt"; printf 'b\n' > "$LV/docs/b.txt"
git -C "$LV" add -A; git -C "$LV" commit -q -m "v work"
run bash -c "cd '$N' && bash '$LANES' verify v --owned 'src/*' 'docs/*'"
assert_rc "$RC" 0 "$OUT"

CASE="lanes: verify fails naming the files outside the owned globs"
run bash -c "cd '$N' && bash '$LANES' verify v --owned 'src/*'"
[ "$RC" -eq 1 ] || fail "expected exit 1, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'docs/b.txt' || fail "out-of-scope file not named: $OUT"
printf '%s' "$OUT" | grep -q 'src/deep/a.txt' && fail "an owned file was reported"
ok

CASE="lanes: verify fails closed (exit 2, never 'in scope') when the diff itself fails"
run bash -c "cd '$N' && bash '$LANES' verify v --owned 'src/*' 'docs/*' --base doesnotexist"
[ "$RC" -eq 2 ] || fail "expected exit 2 for a bad --base, got $RC: $OUT"
printf '%s' "$OUT" | grep -q 'in scope' && fail "a failed diff was reported in scope: $OUT"
ok

CASE="lanes: verify without --owned is a usage error"
run bash -c "cd '$N' && bash '$LANES' verify v"
assert_rc "$RC" 2 "$OUT"

CASE="lanes: verify lists the test files a lane changed, with line counts, and still exits 0"
TR="$(new_repo verify-tests)"
mkdir -p "$TR/tests" "$TR/src"
printf 'assert a\nassert b\nassert c\n' > "$TR/tests/test_a.py"
printf 'x\n' > "$TR/src/app.py"; printf '{}\n' > "$TR/src/latest.json"
git -C "$TR" add -A; git -C "$TR" commit -q -m "tests and src"
TL1="$(cd "$TR" && bash "$LANES" create vt | sed -n 's/.*path=//p')"
printf 'assert a\n' > "$TL1/tests/test_a.py"
printf 'it\n' > "$TL1/src/app.test.ts"
printf 'y\n' > "$TL1/src/app.py"; printf '{"a":1}\n' > "$TL1/src/latest.json"
git -C "$TL1" add -A; git -C "$TL1" commit -q -m "vt work"
run bash -c "cd '$TR' && bash '$LANES' verify vt --owned 'src/*' 'tests/*'"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q '^tests changed: 2 ' || fail "wrong count: $OUT"
printf '%s' "$OUT" | grep -q '^  tests/test_a.py +0 -2$' || fail "removed lines not shown: $OUT"
printf '%s' "$OUT" | grep -q '^  src/app.test.ts +1 -0$' || fail "new test file not shown: $OUT"
printf '%s' "$OUT" | grep -Eq '^  src/(app\.py|latest\.json) ' && fail "a non-test file was listed: $OUT"
ok

CASE="lanes: verify states it when no test file changed (an empty list is not silence)"
TL2="$(cd "$TR" && bash "$LANES" create vn | sed -n 's/.*path=//p')"
lane_commit "$TL2" src/only.py z
run bash -c "cd '$TR' && bash '$LANES' verify vn --owned 'src/*'"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q '^tests changed: 0 ' || fail "no explicit zero: $OUT"
ok

CASE="lanes: verify still lists changed tests when the lane is out of scope (exit 1)"
run bash -c "cd '$TR' && bash '$LANES' verify vt --owned 'src/*'"
[ "$RC" -eq 1 ] || fail "expected exit 1, got $RC: $OUT"
printf '%s' "$OUT" | grep -q '^  tests/test_a.py +0 -2$' || fail "listing missing on the refusal path: $OUT"
ok

CASE="lanes: --help prints the whole subcommand block (the line range still fits the header)"
run bash -c "cd '$TR' && bash '$LANES' --help"
expect_rc "$RC" 2 "$OUT"
printf '%s' "$OUT" | sed -n 1p | grep -q '^Subcommands:' || fail "usage does not start at Subcommands: $OUT"
printf '%s' "$OUT" | tail -1 | grep -q -- '--target defaults to' || fail "usage does not end at the --target line: $(printf '%s' "$OUT" | tail -1)"
ok

# ── runner.sh (fake claude) ─────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-runner"
FAKE="$ROOT_TMP/fakeclaude"
cat > "$FAKE" <<'EOF'
#!/usr/bin/env bash
# Fake `claude -p --output-format json`: logs argv, answers in the measured shape.
if [ "${1:-}" = "--help" ]; then
  printf '  --permission-prompts <target>\n  --exclude-dynamic-system-prompt-sections\n  --tools <tools...>\n'
  [ -n "${FAKE_NO_STRICT:-}" ] || printf '  --strict-mcp-config\n'
  exit 0
fi
stdin="$(cat)"   # the runner sends the prompt on stdin, never as an argument
printf '%s PROMPT: %s' "$*" "$stdin" | tr '\n' ' ' >> "$FAKE_LOG"; echo >> "$FAKE_LOG"   # one line per call
sid="new-$(date +%s%N)"
prev=""
while [ $# -gt 0 ]; do [ "$1" = "--resume" ] && { sid="$2"; prev=1; }; shift; done
ctx="${FAKE_CTX:-1000}"
den='[]'; [ -n "${FAKE_DENY:-}" ] && den='[{"tool_name":"Bash","tool_use_id":"x","tool_input":{"command":"rm -rf build"}}]'
[ -z "${FAKE_DENY_JSON:-}" ] || den="$FAKE_DENY_JSON"
if [ -n "${FAKE_NO_TOTAL:-}" ]; then   # an error result with no total_cost_usd
  printf '{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"%s"}\n' "$sid"
  exit 1
fi
# Like the real CLI, total_cost_usd is the session's running total: $0.01 a call.
n=$(( $(cat "$FAKE_LOG.calls.$sid" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_LOG.calls.$sid"
n="$(awk -v n="$n" 'BEGIN { printf "%.2f", n / 100 }')"
printf '{"type":"result","subtype":"success","is_error":false,"session_id":"%s","num_turns":1,"total_cost_usd":%s,"result":"done %s","permission_denials":%s,"usage":{"input_tokens":5,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0,"output_tokens":10,"iterations":[{"input_tokens":5,"cache_read_input_tokens":%s,"cache_creation_input_tokens":0,"output_tokens":10}]}}\n' "$sid" "$n" "$prev" "$den" "$ctx" "$ctx"
EOF
chmod +x "$FAKE"
export RUNNER_CLAUDE_BIN="$FAKE" FAKE_LOG="$ROOT_TMP/fake.log"
W="$ROOT_TMP/runner-cwd"; mkdir -p "$W"
CFG="$ROOT_TMP/runner-proj"; mkdir -p "$CFG/.claude"
export CLAUDE_PROJECT_DIR="$CFG"   # no project.json yet: models.runner defaults to sonnet

CASE="runner: no project.json -> the runner runs on sonnet"
run bash "$RUNNER" start m0 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model sonnet' || fail "expected --model sonnet: $(tail -1 "$FAKE_LOG")"
grep -q '"model": "sonnet"' "$PARALLEL_STATE_DIR/runners/m0/status.json" || fail "model not recorded"
grep -q '"model_source": "default"' "$PARALLEL_STATE_DIR/runners/m0/status.json" || fail "source not default"
ok

CASE="runner: models.runner in project.json is used, recorded, and kept on resume"
printf '{"models": {"runner": "opus"}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start m1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model opus' || fail "expected --model opus"
printf '{"models": {"runner": "haiku"}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" resume m1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model opus' || fail "resume did not keep the recorded model"
ok

CASE="runner: models.cap lowers models.runner"
printf '{"models": {"runner": "opus", "cap": "sonnet"}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start m2 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model sonnet' || fail "cap not applied"
ok

CASE="runner: --model overrides config, then rotation returns to the configured model"
printf '{"models": {"runner": "haiku"}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start m3 --prompt "x" --cwd "$W" --allowed-tools Read --model opus
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model opus' || fail "override ignored"
grep -q '"model_source": "flag"' "$PARALLEL_STATE_DIR/runners/m3/status.json" || fail "source not flag"
run env FAKE_CTX=360000 bash "$RUNNER" resume m3 --prompt "y"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model opus' || fail "resume did not keep the override model"
run bash "$RUNNER" resume m3 --prompt "z"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--model haiku' || fail "fresh session after rotation did not use models.runner: $(tail -1 "$FAKE_LOG")"
ok
rm -f "$CFG/.claude/project.json"

CASE="runner: start without an allowlist is refused"
run bash "$RUNNER" start w1 --prompt hi --cwd "$W"
assert_rc "$RC" 2 "$OUT"

CASE="runner: start records the session id, flags and context"
run bash "$RUNNER" start w1 --prompt "task one" --cwd "$W" --allowed-tools "Read,Edit" --model sonnet --max-turns 30
expect_rc "$RC" 0 "$OUT"
S1="$(grep -m1 '"session_id"' "$PARALLEL_STATE_DIR/runners/w1/status.json" | sed 's/.*"session_id": "\([^"]*\)".*/\1/')"
[ -n "$S1" ] || fail "no session_id recorded"
tail -1 "$FAKE_LOG" | grep -q -- '--output-format json' || fail "json output not requested"
tail -1 "$FAKE_LOG" | grep -q -- '--permission-mode dontAsk' || fail "default permission mode not dontAsk"
tail -1 "$FAKE_LOG" | grep -q -- '--permission-prompts none' || fail "--permission-prompts none not passed"
tail -1 "$FAKE_LOG" | grep -q -- '--allowed-tools Read,Edit' || fail "allowlist not passed"
tail -1 "$FAKE_LOG" | grep -q -- '--max-turns 30' || fail "max-turns not passed"
[ "$(wc -l < "$PARALLEL_STATE_DIR/runners/w1/events.jsonl")" -eq 1 ] || fail "events.jsonl should have one line"
ok

CASE="runner: --max-turns defaults to 200 when not given"
run bash "$RUNNER" start wturns --prompt "t" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--max-turns 200' || fail "default max-turns is not 200: $(tail -1 "$FAKE_LOG")"
ok

CASE="runner: resume below the threshold passes --resume <id>"
run env FAKE_CTX=100000 bash "$RUNNER" resume w1 --prompt "task two"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- "--resume $S1" || fail "did not resume $S1: $(tail -1 "$FAKE_LOG")"
grep -q '"context_tokens": 100015' "$PARALLEL_STATE_DIR/runners/w1/status.json" || fail "context not recorded from usage.iterations"
ok

CASE="runner: past rotate_at, resume writes a hand-off and starts a fresh session"
run env FAKE_CTX=360000 bash "$RUNNER" resume w1 --prompt "task three"
expect_rc "$RC" 0 "$OUT"
run env FAKE_CTX=1000 bash "$RUNNER" resume w1 --prompt "task four"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'hand-off note' || fail "no rotation reported: $OUT"
[ -f "$PARALLEL_STATE_DIR/runners/w1/handoff-1.md" ] || fail "handoff-1.md not written"
tail -1 "$FAKE_LOG" | grep -q -- '--resume' && fail "fresh session after rotation still passed --resume"
tail -1 "$FAKE_LOG" | grep -q 'Its hand-off note' || fail "the new session was not seeded with the hand-off"
S2="$(grep -m1 '"session_id"' "$PARALLEL_STATE_DIR/runners/w1/status.json" | sed 's/.*"session_id": "\([^"]*\)".*/\1/')"
[ -n "$S2" ] && [ "$S2" != "$S1" ] || fail "new session id not recorded ($S1 -> $S2)"
grep -c '"session_id"' "$PARALLEL_STATE_DIR/runners/w1/status.json" | grep -q '[3-9]' || fail "session history not kept"
ok

CASE="runner: permission denials exit 3, print DENIED and are logged"
run env FAKE_DENY=1 bash "$RUNNER" resume w1 --prompt "task five"
expect_rc "$RC" 3 "$OUT"
printf '%s' "$OUT" | grep -q 'DENIED: Bash' || fail "no DENIED line: $OUT"
[ -s "$PARALLEL_STATE_DIR/runners/w1/denials.jsonl" ] || fail "denials.jsonl empty"
ok

CASE="runner: a denial exits 3 even when the claude process also exits non-zero"
FAKE_RC="$ROOT_TMP/fakeclaude-rc"
printf '#!/usr/bin/env bash\n"%s" "$@"; exit 1\n' "$FAKE" > "$FAKE_RC"; chmod +x "$FAKE_RC"
run env FAKE_DENY=1 RUNNER_CLAUDE_BIN="$FAKE_RC" bash "$RUNNER" resume w1 --prompt "task six"
assert_rc "$RC" 3 "$OUT"

CASE="runner: --task is recorded in status.json and on every later events line"
run bash "$RUNNER" start t1 --prompt "x" --cwd "$W" --allowed-tools Read --task T-42
expect_rc "$RC" 0 "$OUT"
grep -q '"task": "T-42"' "$PARALLEL_STATE_DIR/runners/t1/status.json" || fail "task not in status.json"
run bash "$RUNNER" resume t1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
[ "$(grep -c '"task": "T-42"' "$PARALLEL_STATE_DIR/runners/t1/events.jsonl")" -eq 2 ] || fail "task not on both events lines: $(cat "$PARALLEL_STATE_DIR/runners/t1/events.jsonl")"
run bash "$RUNNER" resume t1 --prompt "z" --task T-43
expect_rc "$RC" 0 "$OUT"
tail -1 "$PARALLEL_STATE_DIR/runners/t1/events.jsonl" | grep -q '"task": "T-43"' || fail "a new --task was not recorded"
ok

CASE="runner: report aggregates calls, cost and denials by runner and by task"
run bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" -c '
import json, sys
r = json.load(sys.stdin)
t = r["by_task"]
assert t["T-42"]["calls"] == 2, t
assert t["T-43"]["calls"] == 1, t
assert abs(r["by_runner"]["t1"]["cost_usd"] - 0.03) < 1e-9, r["by_runner"]["t1"]
assert r["by_runner"]["w1"]["denials"] >= 2, r["by_runner"]["w1"]
assert r["total"]["calls"] == sum(v["calls"] for v in r["by_runner"].values())
' || fail "report totals wrong: $OUT"
grep -q '"session_cost_usd": 0.03' "$PARALLEL_STATE_DIR/runners/t1/events.jsonl" || fail "running session total not recorded: $(cat "$PARALLEL_STATE_DIR/runners/t1/events.jsonl")"
grep -q '"cost_usd": 0.03' "$PARALLEL_STATE_DIR/runners/t1/status.json" || fail "status cost should be 0.03 (per-call deltas), not the summed running totals: $(cat "$PARALLEL_STATE_DIR/runners/t1/status.json")"
run bash "$RUNNER" report
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'by task' || fail "text report missing the by-task table"
assert_match "$OUT" 'T-42'

CASE="runner: report reads lines from before session_cost_usd as running totals"
mkdir -p "$PARALLEL_STATE_DIR/runners/legacy"
printf '%s\n' '{"ts":"t1","mode":"fresh","rc":0,"session_id":"L","cost_usd":0.3}' \
  '{"ts":"t2","mode":"resume","rc":0,"session_id":"L","cost_usd":1.25}' \
  '{"ts":"t3","mode":"resume","rc":0,"session_id":"L","cost_usd":1.87}' \
  '{"ts":"t4","mode":"fresh","rc":0,"session_id":"M","cost_usd":0.5}' > "$PARALLEL_STATE_DIR/runners/legacy/events.jsonl"
run bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" -c '
import json, sys
c = json.load(sys.stdin)["by_runner"]["legacy"]["cost_usd"]
assert abs(c - 2.37) < 1e-9, c
' || fail "legacy running totals were summed: $OUT"
rm -rf "$PARALLEL_STATE_DIR/runners/legacy"
ok

CASE="runner: lean start -- --tools, --strict-mcp-config, exclude-dynamic; prompt on stdin, not argv"
run bash "$RUNNER" start lean1 --prompt "do the lean thing" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
L="$(tail -1 "$FAKE_LOG")"
printf '%s' "$L" | grep -q -- '--tools Bash,Read,Edit,Write,Glob,Grep --strict-mcp-config' || fail "lean tool set not passed: $L"
printf '%s' "$L" | grep -q -- '--exclude-dynamic-system-prompt-sections' || fail "exclude-dynamic not passed: $L"
printf '%s' "$L" | grep -q 'PROMPT: do the lean thing' || fail "prompt not on stdin: $L"
printf '%s' "${L%% PROMPT:*}" | grep -q 'do the lean thing' && fail "prompt also passed as an argument: $L"
grep -q '"rotate_at": 180000' "$PARALLEL_STATE_DIR/runners/lean1/status.json" || fail "default rotate_at is not 180000"
tail -1 "$PARALLEL_STATE_DIR/runners/lean1/events.jsonl" | grep -q '"tools": "Bash,Read,Edit,Write,Glob,Grep"' || fail "tool set not on the events line"
ok

CASE="runner: a claude without --strict-mcp-config gets neither --tools nor it, with a warning"
FAKE_NO_STRICT=1 run bash "$RUNNER" start lean3 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--tools' && fail "--tools passed without --strict-mcp-config: $(tail -1 "$FAKE_LOG")"
assert_match "$OUT" 'lacks --strict-mcp-config'

CASE="runner: a runner with no recorded tool set is told how to move to the lean one"
"$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" -c '
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s.pop("tools", None); json.dump(s, open(p, "w"))
' "$PARALLEL_STATE_DIR/runners/lean3/status.json"
run bash "$RUNNER" resume lean3 --prompt "y"
expect_rc "$RC" 0 "$OUT"
assert_match "$OUT" 'no recorded tool set'

CASE="runner: --tools default passes neither --tools nor --strict-mcp-config"
run bash "$RUNNER" start lean2 --prompt "x" --cwd "$W" --allowed-tools Read --tools default
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--tools\|--strict-mcp-config' && fail "default tool set still restricted: $(tail -1 "$FAKE_LOG")"
ok

CASE="runner: project default allowlist is used, + appends, and the list in force is on every events line"
printf '{"pipeline": {"parallel": {"runner": {"allowed_tools": "Read,Bash(git status:*)", "rotate_at": 200000}}}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start al1 --prompt "x" --cwd "$W"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--allowed-tools Read,Bash(git status:\*)' || fail "config allowlist not passed: $(tail -1 "$FAKE_LOG")"
grep -q '"rotate_at": 200000' "$PARALLEL_STATE_DIR/runners/al1/status.json" || fail "config rotate_at not used"
run bash "$RUNNER" resume al1 --prompt "y" --allowed-tools "+Bash(git diff:*)"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--allowed-tools Read,Bash(git status:\*),Bash(git diff:\*)' || fail "+ did not append: $(tail -1 "$FAKE_LOG")"
[ "$(grep -c '"allowed_tools"' "$PARALLEL_STATE_DIR/runners/al1/events.jsonl")" -eq 2 ] || fail "allowlist not on every events line"
tail -1 "$PARALLEL_STATE_DIR/runners/al1/events.jsonl" | grep -q 'git diff' || fail "events line does not show the widened list"
ok
rm -f "$CFG/.claude/project.json"

CASE="runner: a Bash(<prefix>/:*) entry that can never match is refused, naming it"
run bash "$RUNNER" start dead1 --prompt "x" --cwd "$W" --allowed-tools "Read,Bash(node research/tools/:*)"
expect_rc "$RC" 2 "$OUT"
printf '%s' "$OUT" | grep -q 'Bash(node research/tools/:\*)' || fail "offending entry not named: $OUT"
[ -f "$PARALLEL_STATE_DIR/runners/dead1/status.json" ] && grep -q '"session_id": "' "$PARALLEL_STATE_DIR/runners/dead1/status.json" && fail "a claude call ran despite the refusal"
ok

CASE="runner: verdict.json carries the exit code (3 on denial, 0 on success)"
run env FAKE_DENY=1 bash "$RUNNER" start vd1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 3 "$OUT"
grep -q '"exit": 3' "$PARALLEL_STATE_DIR/runners/vd1/verdict.json" || fail "verdict.json lacks exit 3: $(cat "$PARALLEL_STATE_DIR/runners/vd1/verdict.json")"
grep -q '"result": "denied"' "$PARALLEL_STATE_DIR/runners/vd1/verdict.json" || fail "verdict.json lacks result denied"
run bash "$RUNNER" resume vd1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
grep -q '"exit": 0' "$PARALLEL_STATE_DIR/runners/vd1/verdict.json" || fail "verdict.json not refreshed to exit 0"
ok

CASE="runner: resume --fresh hands off and starts a fresh session below rotate_at"
run bash "$RUNNER" start fr1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
run bash "$RUNNER" resume fr1 --prompt "fix-up: shas abc123, review text" --fresh
expect_rc "$RC" 0 "$OUT"
[ -f "$PARALLEL_STATE_DIR/runners/fr1/handoff-1.md" ] || fail "--fresh wrote no hand-off"
tail -1 "$FAKE_LOG" | grep -q -- '--resume' && fail "--fresh still resumed the old session"
tail -1 "$FAKE_LOG" | grep -q 'fix-up: shas abc123' || fail "the fresh session did not get the prompt"
ok

CASE="runner: a refusal before any claude call leaves a verdict of that refusal, never the last call's"
run bash "$RUNNER" start vs1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
run bash -c "bash '$RUNNER' resume vs1 --prompt y --allowed-tools '+Bash(node a/:*)' | tail -1"
expect_rc "$RC" 0 "$OUT"   # the pipe hides the 2 ...
grep -q '"exit": 2' "$PARALLEL_STATE_DIR/runners/vs1/verdict.json" || fail "stale verdict after a refusal: $(cat "$PARALLEL_STATE_DIR/runners/vs1/verdict.json")"
ok

CASE="runner: an empty --allowed-tools is refused on start and on resume"
run bash "$RUNNER" start em1 --prompt "x" --cwd "$W" --allowed-tools ""
expect_rc "$RC" 2 "$OUT"
run bash "$RUNNER" resume vs1 --prompt "y" --allowed-tools ""
expect_rc "$RC" 2 "$OUT"
grep -q '"allowed_tools": "Read"' "$PARALLEL_STATE_DIR/runners/vs1/status.json" || fail "an empty flag wiped the recorded allowlist"
ok

CASE="runner: + appends without repeating an entry already listed"
run bash "$RUNNER" resume vs1 --prompt "y" --allowed-tools "+Bash(ls:*)"
run bash "$RUNNER" resume vs1 --prompt "z" --allowed-tools "+Bash(ls:*)"
expect_rc "$RC" 0 "$OUT"
grep -q '"allowed_tools": "Read,Bash(ls:\*)"' "$PARALLEL_STATE_DIR/runners/vs1/status.json" || fail "duplicate entry: $(grep allowed_tools "$PARALLEL_STATE_DIR/runners/vs1/status.json")"
ok

CASE="runner: a denied first call after a rotation still clears the hand-off (no re-seeding)"
run bash "$RUNNER" resume vs1 --prompt "a" --fresh
run env FAKE_DENY=1 bash "$RUNNER" resume vs1 --prompt "b" --fresh
expect_rc "$RC" 3 "$OUT"
grep -q '"pending_handoff": null' "$PARALLEL_STATE_DIR/runners/vs1/status.json" || fail "pending_handoff not cleared after a denied call"
ok

CASE="runner: a fresh call gets the default budget of 5"
run bash "$RUNNER" start bg1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--max-budget-usd 5 ' || fail "no default budget: $(tail -1 "$FAKE_LOG")"
ok

CASE="runner: a resume's budget is the session's recorded spend plus the allowance"
run bash "$RUNNER" resume bg1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--max-budget-usd 5.01 ' || fail "wrong resume budget: $(tail -1 "$FAKE_LOG")"
ok

CASE="runner: config max_budget_usd applies, and a flag overrides it"
printf '{"pipeline": {"parallel": {"runner": {"max_budget_usd": 2}}}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start bg2 --prompt "x" --cwd "$W" --allowed-tools Read
tail -1 "$FAKE_LOG" | grep -q -- '--max-budget-usd 2 ' || fail "config budget not used: $(tail -1 "$FAKE_LOG")"
run bash "$RUNNER" start bg3 --prompt "x" --cwd "$W" --allowed-tools Read --max-budget-usd 9
tail -1 "$FAKE_LOG" | grep -q -- '--max-budget-usd 9 ' || fail "flag budget not used: $(tail -1 "$FAKE_LOG")"
rm -f "$CFG/.claude/project.json"
ok

CASE="runner: a budget that is not a positive number is refused"
run bash "$RUNNER" start bg4 --prompt "x" --cwd "$W" --allowed-tools Read --max-budget-usd 0
assert_rc "$RC" 2 "$OUT"

CASE="runner: resume lowers a recorded rotate_at above the ceiling and rotates"
sed -i 's/"rotate_at": 180000/"rotate_at": 350000/' "$PARALLEL_STATE_DIR/runners/bg1/status.json"
run env FAKE_CTX=200000 bash "$RUNNER" resume bg1 --prompt "grow"
run bash "$RUNNER" resume bg1 --prompt "next"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'rotating bg1' || fail "did not rotate: $OUT"
grep -q '"rotate_at": 180000' "$PARALLEL_STATE_DIR/runners/bg1/status.json" || fail "rotate_at not lowered"
ok

CASE="runner: a --rotate-at flag is kept on later resumes"
run bash "$RUNNER" resume bg1 --prompt "a" --rotate-at 250000
run bash "$RUNNER" resume bg1 --prompt "b"
expect_rc "$RC" 0 "$OUT"
grep -q '"rotate_at": 250000' "$PARALLEL_STATE_DIR/runners/bg1/status.json" || fail "flag rotate_at was lowered"
ok

CASE="runner: a configured rotate_at survives a resume where that config is not visible"
printf '{"pipeline": {"parallel": {"runner": {"rotate_at": 220000}}}}\n' > "$CFG/.claude/project.json"
run bash "$RUNNER" start rk1 --prompt "x" --cwd "$W" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
rm -f "$CFG/.claude/project.json"
mkdir -p "$ROOT_TMP/elsewhere"
run env CLAUDE_PROJECT_DIR="$ROOT_TMP/elsewhere" bash "$RUNNER" resume rk1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
grep -q '"rotate_at": 220000' "$PARALLEL_STATE_DIR/runners/rk1/status.json" || fail "config rotate_at was lowered: $OUT"
ok

CASE="runner: a result with no total_cost_usd does not reset the session's recorded spend"
run bash "$RUNNER" start nt1 --prompt "a" --cwd "$W" --allowed-tools Read
run bash "$RUNNER" resume nt1 --prompt "b"
run env FAKE_NO_TOTAL=1 bash "$RUNNER" resume nt1 --prompt "c"
expect_rc "$RC" 1 "$OUT"
run bash "$RUNNER" resume nt1 --prompt "d"
expect_rc "$RC" 0 "$OUT"
tail -1 "$FAKE_LOG" | grep -q -- '--max-budget-usd 5.02 ' || fail "prior spend lost: $(tail -1 "$FAKE_LOG")"
run bash "$RUNNER" report --json
printf '%s' "$OUT" | "$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" -c '
import json, sys
c = json.load(sys.stdin)["by_runner"]["nt1"]["cost_usd"]
assert abs(c - 0.03) < 1e-9, c
' || fail "session spend counted twice: $OUT"
ok

CASE="lanes: held shows in list and unheld clears it"
H="$(new_repo held-repo)"
cd "$H"
run bash "$LANES" create h1
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" create h2
run bash "$LANES" held h1 --until 2026-11-27
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" held h2 --until lane/h1
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" list
printf '%s' "$OUT" | grep -q 'held-until=2026-11-27' || fail "date hold not listed: $OUT"
printf '%s' "$OUT" | grep -q 'held-until=h1$' || fail "lane hold not listed: $OUT"
run bash "$LANES" unheld h1
run bash "$LANES" unheld h2
run bash "$LANES" list
printf '%s' "$OUT" | grep -q 'held-until' && fail "hold not cleared: $OUT"
ok

CASE="lanes: held refuses itself and an unknown lane"
run bash "$LANES" held h1 --until h1
expect_rc "$RC" 2 "$OUT"
run bash "$LANES" held h1 --until nosuch
assert_rc "$RC" 2 "$OUT"
cd "$PLUGIN_ROOT"

CASE="lanes: list prints quiet minutes and marks a lane STALE only past the threshold"
QR="$(new_repo quiet-repo)"
QL="$(cd "$QR" && bash "$LANES" create q1 | sed -n 's/.*path=//p')"
run bash -c "cd '$QR' && bash '$LANES' list"
printf '%s' "$OUT" | grep -Eq $'\tquiet=[0-9]+m' || fail "no quiet field: $OUT"
printf '%s' "$OUT" | grep -q 'STALE' && fail "a new lane is STALE: $OUT"
later=$(( $(date +%s) + 61 * 60 ))
run bash -c "cd '$QR' && LANES_NOW=$later bash '$LANES' list"
printf '%s' "$OUT" | grep -q $'\tSTALE$' || fail "61 quiet minutes not marked STALE: $OUT"
run bash -c "cd '$QR' && LANES_NOW=$later bash '$LANES' list --stale-after 120"
printf '%s' "$OUT" | grep -q 'STALE' && fail "--stale-after 120 was ignored: $OUT"
ok

CASE="lanes: a commit on the lane resets quiet, and a held lane is never STALE"
printf 'w\n' > "$QL/w.txt"; git -C "$QL" add w.txt
GIT_COMMITTER_DATE="@$later +0000" git -C "$QL" commit -q -m "lane work"
run bash -c "cd '$QR' && LANES_NOW=$(( later + 120 )) bash '$LANES' list"
printf '%s' "$OUT" | grep -q $'\tquiet=2m' || fail "a commit did not reset quiet: $OUT"
printf '%s' "$OUT" | grep -q 'STALE' && fail "STALE two minutes after a commit: $OUT"
run bash -c "cd '$QR' && bash '$LANES' held q1 --until 2099-01-01"
run bash -c "cd '$QR' && LANES_NOW=$(( later + 100000 )) bash '$LANES' list"
printf '%s' "$OUT" | grep -q 'held-until=2099-01-01$' || fail "held-until is no longer the last field: $OUT"
printf '%s' "$OUT" | grep -q 'STALE' && fail "a held lane is STALE: $OUT"
ok

CASE="lanes: --stale-after refuses anything but a whole number of minutes"
run bash -c "cd '$QR' && bash '$LANES' list --stale-after soon"
expect_rc "$RC" 2 "$OUT"
run bash -c "cd '$QR' && bash '$LANES' list --stale-after 0"
assert_rc "$RC" 2 "$OUT"

# ── landing integrity: review gate, flake triage, migration numbers ─────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-review"
V="$(new_repo review-repo)"
mkdir -p "$V/.claude"
printf '{"pipeline": {"parallel": {"gate_command": "sh test.sh", "review_required_paths": ["guard/", "**/*.env"]}}}\n' > "$V/.claude/project.json"
mk_lane() { cd "$1" && bash "$LANES" create "$2" | sed -n 's/.*path=//p'; }
add_commit() {  # add_commit <lane-path> <file> <content>
  mkdir -p "$1/$(dirname "$2")"; printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add -f "$2"; git -C "$1" commit -q -m "edit $2"
}
LV="$(mk_lane "$V" money)"
add_commit "$LV" guard/rules.txt v1

CASE="review gate: a protected path with no recorded review is refused (exit 7)"
before="$(git -C "$V" rev-parse main)"
run bash -c "cd '$V' && bash '$MQ' land lane/money"
expect_rc "$RC" 7 "$OUT"
printf '%s' "$OUT" | grep -q 'protected: guard/rules.txt' || fail "path not named: $OUT"
[ "$(git -C "$V" rev-parse main)" = "$before" ] || fail "main moved"
ok

CASE="review gate: reviewed refuses a non-sha and a commit that is not on the lane"
run bash -c "cd '$V' && bash '$LANES' reviewed money HEAD"
expect_rc "$RC" 2 "$OUT"
stray="$(git -C "$V" commit-tree -m stray "main^{tree}")"
run bash -c "cd '$V' && bash '$LANES' reviewed money $stray"
assert_rc "$RC" 1 "$OUT"

CASE="review gate: a head past the reviewed sha is refused, naming what changed after review"
seen="$(git -C "$LV" rev-parse HEAD)"
run bash -c "cd '$V' && bash '$LANES' reviewed money $seen --verdict accept"
expect_rc "$RC" 0 "$OUT"
add_commit "$LV" late.txt after
run bash -c "cd '$V' && bash '$MQ' land lane/money"
expect_rc "$RC" 7 "$OUT"
printf '%s' "$OUT" | grep -q 'changed after review: late.txt' || fail "late path not named: $OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"refused-review"' || fail "verdict not logged"
ok

CASE="review gate: a later non-accept verdict refuses"
run bash -c "cd '$V' && bash '$LANES' reviewed money $(git -C "$LV" rev-parse HEAD) --verdict reject"
run bash -c "cd '$V' && bash '$MQ' land lane/money"
expect_rc "$RC" 7 "$OUT"
assert_match "$OUT" "verdict is 'reject'"

CASE="review gate: an accept of the current head lands"
run bash -c "cd '$V' && bash '$LANES' reviewed money $(git -C "$LV" rev-parse HEAD)"
run bash -c "cd '$V' && bash '$MQ' land lane/money"
assert_rc "$RC" 0 "$OUT"

CASE="review gate: a lane outside the protected paths needs no review"
LV2="$(mk_lane "$V" docs)"
add_commit "$LV2" notes.txt n
run bash -c "cd '$V' && bash '$MQ' land lane/docs"
assert_rc "$RC" 0 "$OUT"

CASE="review gate: a leading **/ matches a root file"
LV3="$(mk_lane "$V" envfile)"
add_commit "$LV3" prod.env x
run bash -c "cd '$V' && bash '$MQ' land lane/envfile"
assert_rc "$RC" 7 "$OUT"

CASE="review gate: a path git would C-quote is still protected"
LV4="$(mk_lane "$V" quoted)"
add_commit "$LV4" 'guard/pay"x.py' q
run bash -c "cd '$V' && bash '$MQ' land lane/quoted"
expect_rc "$RC" 7 "$OUT"
assert_match "$OUT" 'protected: guard/pay"x.py'

CASE="review gate: an entry that can never match refuses (braces, ./, a folder with no /)"
LV5="$(mk_lane "$V" deadentry)"
add_commit "$LV5" engine/ledger/post.py p
for entry in 'engine/ledger' './engine/' '/engine/' 'engine/{ledger,quals}/' 'engine/*/ledger'; do
  printf '{"pipeline": {"parallel": {"gate_command": "true", "review_required_paths": ["%s"]}}}\n' "$entry" > "$V/.claude/project.json"
  run bash -c "cd '$V' && bash '$MQ' land lane/deadentry --dry-run"
  [ "$RC" -eq 7 ] || fail "entry $entry: expected exit 7, got $RC: $OUT"
  printf '%s' "$OUT" | grep -q 'can never match' || fail "entry $entry: $OUT"
done
ok

CASE="review gate: file globs and folder globs ending in / are accepted and match"
add_commit "$LV5" lib/guard.js g
add_commit "$LV5" src/a/config.py c
for pair in '**/guard.js=lib/guard.js' 'src/*/config.py=src/a/config.py' 'eng*/ledger/=engine/ledger/post.py'; do
  entry="${pair%%=*}"
  printf '{"pipeline": {"parallel": {"gate_command": "true", "review_required_paths": ["%s"]}}}\n' "$entry" > "$V/.claude/project.json"
  run bash -c "cd '$V' && bash '$MQ' land lane/deadentry --dry-run"
  [ "$RC" -eq 7 ] || fail "entry $entry: expected exit 7, got $RC: $OUT"
  printf '%s' "$OUT" | grep -q "protected: ${pair#*=}" || fail "entry $entry: $OUT"
done
ok

CASE="review gate: a wrong-typed key refuses instead of switching the check off"
printf '{"pipeline": {"parallel": {"review_required_paths": "guard/"}}}\n' > "$V/.claude/project.json"
run bash -c "cd '$V' && bash '$MQ' land lane/envfile --test-cmd true"
assert_rc "$RC" 7 "$OUT"

export PARALLEL_STATE_DIR="$ROOT_TMP/state-flake"
F="$(new_repo flake-repo)"
mkdir -p "$F/.claude"
# The gate always fails and names one check; the rerun passes only for "wobbly".
printf '{"pipeline": {"parallel": {"gate_command": "echo merge-queue-failed-check: wobbly; echo merge-queue-gate-complete: failed=1; exit 1", "rerun_check_command": "echo rerun {check}; test {check} = wobbly"}}}\n' > "$F/.claude/project.json"
LF="$(mk_lane "$F" f1)"
add_commit "$LF" f.txt f

CASE="flake: only the failing check is rerun; a pass lands and is logged as flake:<check>"
run bash -c "cd '$F' && bash '$MQ' land lane/f1 --dry-run"
expect_rc "$RC" 0 "$OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"flake":"flake:wobbly"' || fail "flake not logged"
grep -q '^merge-queue-failed-check: wobbly' "$PARALLEL_STATE_DIR/merge-queue.logs/lane-f1-1.log" || fail "attempt 1 log missing"
grep -q '^rerun wobbly' "$PARALLEL_STATE_DIR/merge-queue.logs/lane-f1-2.log" || fail "attempt 2 log missing"
ok

CASE="flake: a check with two flakes in 7 days is not rerun"
run bash -c "cd '$F' && bash '$MQ' land lane/f1 --dry-run"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$F' && bash '$MQ' land lane/f1"
expect_rc "$RC" 4 "$OUT"
printf '%s' "$OUT" | grep -q 'FLAKE LIMIT' || fail "no limit message: $OUT"
[ ! -e "$PARALLEL_STATE_DIR/merge-queue.logs/lane-f1-6.log" ] || fail "the check was rerun past the limit"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"flake-limit"' || fail "verdict not flake-limit"
ok

CASE="flake: records older than 7 days do not count"
sed -i 's/"ts":"[0-9]\{4\}/"ts":"2000/' "$PARALLEL_STATE_DIR/merge-queue.jsonl"
run bash -c "cd '$F' && bash '$MQ' land lane/f1 --dry-run"
assert_rc "$RC" 0 "$OUT"

CASE="flake: a failing rerun, two named checks and an unsafe name all stay tests-failed"
for gate in 'echo merge-queue-failed-check: broken; echo merge-queue-gate-complete: failed=1; exit 1' \
            'echo merge-queue-failed-check: wobbly; echo merge-queue-failed-check: other; echo merge-queue-gate-complete: failed=1; exit 1' \
            'echo "merge-queue-failed-check: x;touch /nonexistent"; echo merge-queue-gate-complete: failed=1; exit 1'; do
  run bash -c 'cd "$1" && bash "$2" land lane/f1 --test-cmd "$3"' _ "$F" "$MQ" "$gate"
  [ "$RC" -eq 4 ] || fail "expected exit 4 for [$gate], got $RC: $OUT"
  tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"tests-failed"' || fail "not tests-failed for [$gate]"
  tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"flake"' && fail "flake logged for [$gate]"
done
ok

CASE="flake: a gate that did not show it reached its end with one failure is not rerun"
for gate in 'echo merge-queue-failed-check: wobbly; exit 137' \
            'echo merge-queue-failed-check: wobbly; exit 1' \
            'echo merge-queue-failed-check: wobbly; echo merge-queue-gate-complete: failed=1; exit 137' \
            'echo merge-queue-failed-check: wobbly; echo merge-queue-gate-complete: failed=2; exit 1' \
            'echo merge-queue-failed-check: wobbly; echo merge-queue-gate-complete: failed=1; echo coverage too low; exit 1'; do
  run bash -c 'cd "$1" && bash "$2" land lane/f1 --dry-run --test-cmd "$3"' _ "$F" "$MQ" "$gate"
  [ "$RC" -eq 4 ] || fail "expected exit 4 for [$gate], got $RC: $OUT"
  printf '%s' "$OUT" | grep -q 'rerunning' && fail "rerun for [$gate]: $OUT"
done
ok

CASE="queue log: last-test.log shows the running test, and earlier attempt logs are kept"
first_log="$(cat "$PARALLEL_STATE_DIR/merge-queue.logs/lane-f1-1.log")"
run bash -c 'cd "$1" && bash "$2" land lane/f1 --dry-run --test-cmd "$3"' _ "$F" "$MQ" \
  "echo live-marker; cp '$PARALLEL_STATE_DIR/merge-queue.last-test.log' '$ROOT_TMP/seen.log'"
expect_rc "$RC" 0 "$OUT"
grep -qx 'live-marker' "$ROOT_TMP/seen.log" || fail "during the run it held: $(cat "$ROOT_TMP/seen.log")"
[ "$(cat "$PARALLEL_STATE_DIR/merge-queue.logs/lane-f1-1.log")" = "$first_log" ] || fail "an earlier attempt log was overwritten"
ok

CASE="flake: unset rerun_check_command means no rerun"
printf '{"pipeline": {"parallel": {"gate_command": "echo merge-queue-failed-check: wobbly; exit 1"}}}\n' > "$F/.claude/project.json"
run bash -c "cd '$F' && bash '$MQ' land lane/f1"
expect_rc "$RC" 4 "$OUT"
printf '%s' "$OUT" | grep -q 'rerunning' && fail "rerun while the feature is off: $OUT"
ok

export PARALLEL_STATE_DIR="$ROOT_TMP/state-mig"
G="$(new_repo mig-repo)"
mkdir -p "$G/.claude" "$G/db/versions"
printf 'x\n' > "$G/db/versions/0101_base.py"
git -C "$G" add db && git -C "$G" commit -q -m versions
printf '{"pipeline": {"parallel": {"gate_command": "true", "migrations_dir": "db/versions/"}}}\n' > "$G/.claude/project.json"
LA="$(mk_lane "$G" ma)"
LB="$(mk_lane "$G" mb)"

CASE="migrations: reservations count up from the target's highest number"
run bash -c "cd '$G' && bash '$LANES' reserve-migration ma"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'reserved: 0102 ' || fail "first number: $OUT"
run bash -c "cd '$G' && bash '$LANES' reserve-migration mb --dir db/versions"
expect_rc "$RC" 0 "$OUT"
assert_match "$OUT" 'reserved: 0103 '

CASE="migrations: a folder the target does not have is refused"
run bash -c "cd '$G' && bash '$LANES' reserve-migration ma --dir db/nosuch"
assert_rc "$RC" 1 "$OUT"

CASE="migrations: a number reserved by another lane is refused"
add_commit "$LB" db/versions/0102_mine.py b
run bash -c "cd '$G' && bash '$MQ' land lane/mb"
expect_rc "$RC" 7 "$OUT"
assert_match "$OUT" 'number 0102 is reserved by lane/ma'

CASE="migrations: the reserving lane lands its own number"
add_commit "$LA" db/versions/0102_theirs.py a
run bash -c "cd '$G' && bash '$MQ' land lane/ma"
assert_rc "$RC" 0 "$OUT"

CASE="migrations: a number already on the target is refused, even with the reservation released"
run bash -c "cd '$G' && bash '$LANES' release-migration ma"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$G' && bash '$MQ' land lane/mb"
expect_rc "$RC" 7 "$OUT"
assert_match "$OUT" 'number 0102 is taken by db/versions/0102_theirs.py (already on main)'

CASE="migrations: unset migrations_dir leaves the check off"
printf '{"pipeline": {"parallel": {"gate_command": "true"}}}\n' > "$G/.claude/project.json"
run bash -c "cd '$G' && bash '$MQ' land lane/mb --dry-run"
assert_rc "$RC" 0 "$OUT"

CASE="migrations: remove drops the lane's reservations"
run bash -c "cd '$G' && bash '$LANES' remove mb --force"
expect_rc "$RC" 0 "$OUT"
grep -q '^mb' "$PARALLEL_STATE_DIR/reservations.tsv" && fail "reservation kept after remove"
ok

CASE="migrations: a revision whose name git would C-quote is still checked"
printf '{"pipeline": {"parallel": {"gate_command": "true", "migrations_dir": "db/versions"}}}\n' > "$G/.claude/project.json"
LQ="$(mk_lane "$G" mq)"
add_commit "$LQ" 'db/versions/0101_"dup.py' q
run bash -c "cd '$G' && bash '$MQ' land lane/mq --dry-run"
expect_rc "$RC" 7 "$OUT"
assert_match "$OUT" 'number 0101 is taken by db/versions/0101_base.py'

CASE="migrations: a migrations_dir neither side has refuses instead of switching the check off"
printf '{"pipeline": {"parallel": {"gate_command": "true", "migrations_dir": "db/version"}}}\n' > "$G/.claude/project.json"
run bash -c "cd '$G' && bash '$MQ' land lane/mq --dry-run"
expect_rc "$RC" 7 "$OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"refused-config"' || fail "not refused-config: $OUT"
ok

CASE="migrations: remove with a busy reservations lock removes nothing"
run bash -c "cd '$G' && bash '$LANES' reserve-migration mq --dir db/versions"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$G' && bash '$LEASE' acquire migration-reservations --holder crashed --ttl 60"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$G' && bash '$LANES' remove mq --force"
expect_rc "$RC" 3 "$OUT"
[ -d "$LQ" ] || fail "the lane folder was removed"
git -C "$G" show-ref --verify --quiet refs/heads/lane/mq || fail "the lane branch was deleted"
run bash -c "cd '$G' && bash '$LEASE' release migration-reservations --holder crashed"
assert_rc "$RC" 0 "$OUT"

CASE="migrations: the reservations lease is released in a repo whose path has a quote"
export PARALLEL_STATE_DIR="$ROOT_TMP/state of it's"
Q="$(new_repo "my repo's")"
mkdir -p "$Q/db"; printf 'x\n' > "$Q/db/0001_a.sql"
git -C "$Q" add db && git -C "$Q" commit -q -m db
cd "$Q"
run bash "$LANES" create qa
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" reserve-migration qa --dir db
expect_rc "$RC" 0 "$OUT"
run bash "$LEASE" list
cd "$PLUGIN_ROOT"
printf '%s' "$OUT" | grep -q 'migration-reservations' && fail "lease still held: $OUT"
ok

# ── event stream (events.v1.jsonl) and report --json ────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-events"
EVF="$PARALLEL_STATE_DIR/events.v1.jsonl"
PYB="$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)"
E="$(new_repo events-repo)"
mkdir -p "$E/.claude"
export CLAUDE_PROJECT_DIR="$E"   # no runner settings left over from earlier cases
printf '{"pipeline": {"parallel": {"gate_command": "echo merge-queue-failed-check: tests/unit/wob.test; test ! -e FAIL"}}}\n' > "$E/.claude/project.json"
cd "$E"

# evcheck <python> [args]: `evs` is every event, `of(type)` filters, a = args.
evcheck() {
  local code="$1"; shift
  "$PYB" -c '
import json, sys
evs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
def of(t): return [e for e in evs if e["type"] == t]
a = sys.argv[3:]
exec(sys.argv[2])
' "$EVF" "$code" "$@" || fail "event check failed: $(cat "$EVF")"
}

CASE="events: lanes.sh create writes lane.opened with the stored lane_id, area and base"
LE="$(mk_lane "$E" api-one)"; cd "$E"
LID="$(cut -d' ' -f1 "$(git -C "$LE" rev-parse --absolute-git-dir)/lane-id")"
evcheck '
e, = of("lane.opened")
assert e["lane_id"] == a[0] and a[0].startswith("api-one."), e
assert e["area"] == "api" and e["base_sha"] == a[1], e
' "$LID" "$(git -C "$E" rev-parse main)"
ok

CASE="events: runner.call carries the lane_id of its --cwd lane; a fresh call has no resume_reason"
run bash "$RUNNER" start ev1 --prompt "x" --cwd "$LE" --allowed-tools Read --model sonnet
expect_rc "$RC" 0 "$OUT"
evcheck '
e, = of("runner.call")
assert (e["lane_id"], e["runner"], e["attempt"], e["mode"], e["resume_reason"]) == (a[0], "ev1", 1, "fresh", None), e
assert (e["model"], e["num_turns"], e["context_tokens"], e["is_error"], e["rc"]) == ("sonnet", 1, 1015, False, 0), e
assert abs(e["cost_delta_usd"] - 0.01) < 1e-9, e
' "$LID"
ok

CASE="events: cost_delta_usd is the call's cost, never the session's running total"
run bash "$RUNNER" resume ev1 --prompt "y" --reason tests_failed
expect_rc "$RC" 0 "$OUT"
grep -q '"session_cost_usd": 0.02' "$PARALLEL_STATE_DIR/runners/ev1/events.jsonl" || fail "fake did not report a running total"
evcheck '
e = of("runner.call")[-1]
assert e["mode"] == "resume" and e["resume_reason"] == "tests_failed" and e["attempt"] == 2, e
assert abs(e["cost_delta_usd"] - 0.01) < 1e-9, e
'
ok

CASE="events: each denial gets a tool and a shape; the command and path text never reach the stream"
D='[{"tool_name":"Bash","tool_input":{"command":"git commit -m \"SEKRET a && b > c\""}},
{"tool_name":"Bash","tool_input":{"command":"git -C SEKRET add file"}},
{"tool_name":"Bash","tool_input":{"command":"cd SEKRET && git commit -m x"}},
{"tool_name":"Bash","tool_input":{"command":"cat <<EOF > SEKRET\nbody\nEOF"}},
{"tool_name":"Bash","tool_input":{"command":"sed -i s/SEKRET/b/ file"}},
{"tool_name":"Write","tool_input":{"file_path":"/r/.claude/hooks/SEKRET.js","content":"SEKRET"}},
{"tool_name":"Write","tool_input":{"file_path":"/r/x.lanes/one/.claude/results/SEKRET.md"}},
{"tool_name":"Bash","tool_input":{"command":"ls SEKRET"}},
{"tool_name":"SEKRET with spaces","tool_input":{"command":"SEKRET"}}]'
run env FAKE_DENY_JSON="$(printf '%s' "$D" | tr '\n' ' ')" bash "$RUNNER" resume ev1 --prompt "z"
expect_rc "$RC" 3 "$OUT"
evcheck '
got = [(e["tool"], e["shape"]) for e in of("runner.denial")]
want = [("Bash", "git_commit"), ("Bash", "git_add"), ("Bash", "chained"), ("Bash", "redirect_or_heredoc"),
        ("Bash", "sed_inplace"), ("Write", "protected_path"), ("Write", "lanes_path_write"),
        ("Bash", "read_cmd"), ("other", "other")]
assert got == want, got
assert "SEKRET" not in open(sys.argv[1]).read()
assert set(of("runner.denial")[0]) == {"schema", "event_id", "ts", "type", "lane_id", "runner", "attempt", "tool", "shape"}
c = of("runner.call")[-1]
assert c["denials"] == 9 and c["resume_reason"] == "other", c
'
ok

CASE="events: a rotation's hand-off turn is resume_reason=rotate; the call after keeps its own reason"
run bash "$RUNNER" resume ev1 --prompt "w" --fresh --reason review_fix
expect_rc "$RC" 0 "$OUT"
evcheck '
h, f = of("runner.call")[-2:]
assert (h["mode"], h["resume_reason"]) == ("resume", "rotate"), h
assert (f["mode"], f["resume_reason"]) == ("fresh", "review_fix"), f
'
ok

CASE="events: an unknown --reason is refused"
run bash "$RUNNER" resume ev1 --prompt "v" --reason because
assert_rc "$RC" 2 "$OUT"

CASE="events: --lane sets the lane_id when the runner's folder is not the lane"
run bash "$RUNNER" start ev2 --prompt "x" --cwd "$E" --lane api-one --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
evcheck 'assert of("runner.call")[-1]["lane_id"] == a[0], of("runner.call")[-1]' "$LID"
ok

CASE="events: lanes.sh reviewed writes review.verdict with the round and reviewer model"
add_commit "$LE" FAIL x
run bash "$LANES" reviewed api-one "$(git -C "$LE" rev-parse HEAD)" --verdict fix --reviewer-model opus
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" reviewed api-one "$(git -C "$LE" rev-parse HEAD)"
expect_rc "$RC" 0 "$OUT"
evcheck '
x, y = of("review.verdict")
assert (x["lane_id"], x["round"], x["verdict"], x["reviewer_model"]) == (a[0], 1, "fix", "opus"), x
assert (y["round"], y["verdict"], y["reviewer_model"]) == (2, "accept", None), y
' "$LID"
ok

CASE="events: a failed landing is a queue.attempt with the check's name, not its path"
run bash "$MQ" land lane/api-one
expect_rc "$RC" 4 "$OUT"
evcheck '
e, = of("queue.attempt")
assert (e["lane_id"], e["attempt"], e["result"], e["failed_check"], e["flake_suspected"]) == (a[0], 1, "tests-failed", "wob.test", False), e
assert isinstance(e["duration_s"], int) and e["old_sha"] == a[1] and e["new_sha"], e
' "$LID" "$(git -C "$E" rev-parse main)"
ok

CASE="events: a landing records result=landed with the old and new sha"
before="$(git -C "$E" rev-parse main)"
git -C "$LE" rm -q FAIL; git -C "$LE" commit -q -m unfail
add_commit "$LE" feature.txt f
run bash "$MQ" land lane/api-one
expect_rc "$RC" 0 "$OUT"
evcheck '
e = of("queue.attempt")[-1]
assert (e["lane_id"], e["attempt"], e["result"], e["old_sha"], e["new_sha"]) == (a[0], 2, "landed", a[1], a[2]), e
' "$LID" "$before" "$(git -C "$E" rev-parse main)"
ok

CASE="events: a rerun that passes is flake_suspected"
printf '{"pipeline": {"parallel": {"gate_command": "echo merge-queue-failed-check: wobbly; echo merge-queue-gate-complete: failed=1; exit 1", "rerun_check_command": "true {check}"}}}\n' > "$E/.claude/project.json"
LF2="$(mk_lane "$E" web-two)"; cd "$E"
add_commit "$LF2" web.txt w
run bash "$MQ" land lane/web-two
expect_rc "$RC" 0 "$OUT"
evcheck '
e = of("queue.attempt")[-1]
assert (e["result"], e["failed_check"], e["flake_suspected"]) == ("landed", "wobbly", True), e
'
ok

CASE="events: lease.taken once (a renewal is not a take) and lease.released with held_s"
run env LEASE_NOW=1000 bash "$LEASE" acquire evdb --holder alice --ttl 600
expect_rc "$RC" 0 "$OUT"
run env LEASE_NOW=1010 bash "$LEASE" renew evdb --holder alice --ttl 600
expect_rc "$RC" 0 "$OUT"
run env LEASE_NOW=1042 bash "$LEASE" release evdb --holder alice
expect_rc "$RC" 0 "$OUT"
run env LEASE_NOW=2000 bash "$LEASE" acquire evport --holder bob --ttl 5
expect_rc "$RC" 0 "$OUT"
run env LEASE_NOW=3000 bash "$LEASE" sweep
expect_rc "$RC" 0 "$OUT"
evcheck '
db = [(e["type"], e["held_s"]) for e in evs if e.get("resource") == "evdb"]
assert db == [("lease.taken", None), ("lease.released", 42)], db
x = [e for e in of("lease.released") if e["resource"] == "evport"]
assert len(x) == 1 and x[0]["held_s"] == 5 and x[0]["expired"] is True, x
'
ok

CASE="events: runner.sh tick writes loop.tick; both counts are required"
run bash "$RUNNER" tick --lanes-open 3 --needs-operator 1
expect_rc "$RC" 0 "$OUT"
evcheck 'e, = of("loop.tick"); assert (e["lanes_open"], e["needs_operator"], e["lane_id"]) == (3, 1, None), e'
run bash "$RUNNER" tick --lanes-open 3
assert_rc "$RC" 2 "$OUT"

CASE="events: lanes.sh remove writes lane.closed with the same lane_id"
run bash "$LANES" remove api-one --force
expect_rc "$RC" 0 "$OUT"
evcheck '
e, = of("lane.closed")
assert (e["lane_id"], e["area"], e["forced"]) == (a[0], "api", True) and e["base_sha"], e
' "$LID"
ok

CASE="events: free text and undeclared fields never get in; every line has the envelope"
"$PYB" "$PLUGIN_ROOT/scripts/events.py" emit "$PARALLEL_STATE_DIR" runner.denial 'tool=rm -rf SEKRET' 'shape=SEKRET text' 'command=SEKRET' 'lane_id=/home/SEKRET'
evcheck '
import re
e = evs[-1]
assert (e["tool"], e["shape"], e["lane_id"]) == ("other", "other", None) and "command" not in e, e
assert "SEKRET" not in open(sys.argv[1]).read()
for x in evs:
    assert x["schema"] == "opa.event/1", x
    assert {"event_id", "ts", "type", "lane_id", "runner", "attempt"} <= set(x), x
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", x["ts"]), x
assert len({x["event_id"] for x in evs}) == len(evs)
'
ok

CASE="events: a bad ts is replaced with now; report skips a record without a ts or type"
TSS="$ROOT_TMP/state-badts"
run "$PYB" "$PLUGIN_ROOT/scripts/events.py" queue "$TSS" "$E" ts=SEKRET result=landed -- lane/none
expect_rc "$RC" 0 "$OUT"
grep -q 'SEKRET' "$TSS/events.v1.jsonl" && fail "a bad ts reached the stream"
grep -Eq '"ts":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z"' "$TSS/events.v1.jsonl" || fail "ts not replaced: $(cat "$TSS/events.v1.jsonl")"
printf '%s\n' '{"schema":"opa.event/1","type":"runner.call"}' \
  '{"schema":"opa.event/1","ts":5,"type":"runner.call"}' \
  '{"schema":"opa.event/1","ts":"2026-01-01T00:00:00Z"}' >> "$TSS/events.v1.jsonl"
run env PARALLEL_STATE_DIR="$TSS" bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
t = json.load(sys.stdin)["totals"]
assert t["calls"] == 0 and t["landings"] == 1, t
' || fail "hand-edited lines not skipped: $OUT"
ok

CASE="report: --json is opa.report/1 with per-day and total figures from the stream"
run bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
r = json.load(sys.stdin)
assert r["schema"] == "opa.report/1" and r["since"] is None and r["source"] == "events", r
t = r["totals"]
assert t["calls"] == 6 and t["calls_with_denial"] == 1 and abs(t["denial_share"] - 1 / 6) < 1e-3, t
assert abs(t["cost_usd"] - t["cost_fresh_usd"] - t["cost_resume_usd"]) < 1e-9 and t["cost_usd"] > 0, t
assert len(t["top_denial_shapes"]) == 5, t
# api-one: five of its calls came before its one landing; web-two had none.
assert t["landings"] == 2 and t["landings_joined"] == 1, t
assert abs(t["cost_per_landing_usd"] - t["cost_usd"]) < 1e-9, t
assert t["queue_attempts"] == 3 and t["tests_failed"] == 1 and t["flakes"] == 1, t
assert abs(t["tests_failed_rate"] - 1 / 3) < 1e-3 and t["tests_failed_resumes"] == 1, t
assert sum(d["calls"] for d in r["days"]) == 6 and all("date" in d for d in r["days"]), r["days"]
assert r["total"]["calls"] == 6 and "ev1" in r["by_runner"], r
' || fail "report --json wrong: $OUT"
ok

CASE="report: --since drops earlier days; a bad date is refused; the text report still works"
run bash "$RUNNER" report --json --since 2999-01-01
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
r = json.load(sys.stdin)
assert r["since"] == "2999-01-01" and r["days"] == [] and r["totals"]["calls"] == 0, r
assert r["total"]["calls"] == 0 and r["by_runner"] == {}, r
' || fail "--since not applied: $OUT"
run bash "$RUNNER" report --since yesterday
expect_rc "$RC" 2 "$OUT"
run bash "$RUNNER" report
expect_rc "$RC" 0 "$OUT"
assert_match "$OUT" 'by runner'

CASE="report: without a stream the older files are read, joined by lane name; --since filters days"
export PARALLEL_STATE_DIR="$ROOT_TMP/state-legacy"
mkdir -p "$PARALLEL_STATE_DIR/runners/old-lane"
printf '%s\n' '{"ts":"2026-01-01T10:00:00Z","mode":"fresh","session_id":"L","session_cost_usd":0.5,"denials":1}' \
  '{"ts":"2026-01-02T10:00:00Z","mode":"resume","session_id":"L","session_cost_usd":0.75}' > "$PARALLEL_STATE_DIR/runners/old-lane/events.jsonl"
printf '%s\n' '{"ts":"2026-01-01T10:00:00Z","denial":{"tool_name":"Bash","tool_input":{"command":"git add SEKRET"}}}' > "$PARALLEL_STATE_DIR/runners/old-lane/denials.jsonl"
printf '%s\n' '{"ts":"2026-01-02T11:00:00Z","branch":"lane/old-lane","result":"landed"}' > "$PARALLEL_STATE_DIR/merge-queue.jsonl"
run bash "$RUNNER" report --json --since 2026-01-02
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
text = sys.stdin.read()
r = json.loads(text)
d, = r["days"]
assert r["source"] == "legacy" and d["date"] == "2026-01-02" and d["calls"] == 1, r
assert abs(d["cost_usd"] - 0.25) < 1e-9 and abs(d["cost_per_landing_usd"] - 0.75) < 1e-9, d
assert "SEKRET" not in text
' || fail "legacy report wrong: $OUT"
run bash "$RUNNER" report --json
printf '%s' "$OUT" | grep -q '"git_add"' || fail "legacy denial shape missing: $OUT"
ok

export PARALLEL_STATE_DIR="$ROOT_TMP/state-detached"
EVF="$PARALLEL_STATE_DIR/events.v1.jsonl"
H2="$(new_repo detached-repo)"
export CLAUDE_PROJECT_DIR="$H2"
LD="$(mk_lane "$H2" foo)"; cd "$H2"
DID="$(cut -d' ' -f1 "$(git -C "$LD" rev-parse --absolute-git-dir)/lane-id")"
add_commit "$LD" foo.txt f

CASE="events: a runner in a lane on a detached HEAD keeps the lane's id (new and resumed)"
run bash "$RUNNER" start d1 --prompt "x" --cwd "$LD" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
git -C "$LD" checkout -q --detach
run bash "$RUNNER" resume d1 --prompt "y"
expect_rc "$RC" 0 "$OUT"
run bash "$RUNNER" start d2 --prompt "x" --cwd "$LD" --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
evcheck 'assert [e["lane_id"] for e in of("runner.call")] == [a[0]] * 3, of("runner.call")' "$DID"
grep -q "\"lane_id\": \"$DID\"" "$PARALLEL_STATE_DIR/runners/d1/status.json" || fail "status.json lost the lane id"
ok

CASE="events: a landing of a lane whose worktree is gone joins by the stream's id"
git -C "$LD" checkout -q lane/foo
run bash "$RUNNER" start d3 --prompt "x" --cwd "$H2" --lane foo --allowed-tools Read
expect_rc "$RC" 0 "$OUT"
git -C "$H2" worktree remove "$LD"
run bash "$MQ" land lane/foo --test-cmd true
expect_rc "$RC" 0 "$OUT"
evcheck 'assert of("queue.attempt")[-1]["lane_id"] == a[0], of("queue.attempt")[-1]' "$DID"
ok

CASE="events: reviewed and remove keep the lane's id after its worktree is gone"
run bash "$LANES" reviewed foo "$(git -C "$H2" rev-parse lane/foo)"
expect_rc "$RC" 0 "$OUT"
run bash "$LANES" remove foo --force
expect_rc "$RC" 0 "$OUT"
evcheck 'assert [of(t)[-1]["lane_id"] for t in ("review.verdict", "lane.closed")] == [a[0]] * 2, evs[-2:]' "$DID"
ok

CASE="events: a --lane runner resumed after the lane is removed keeps its recorded id"
run bash "$RUNNER" resume d3 --prompt "y"
expect_rc "$RC" 0 "$OUT"
evcheck 'assert of("runner.call")[-1]["lane_id"] == a[0], of("runner.call")[-1]' "$DID"
ok

CASE="report: a mixed report keeps every older-file record that has no twin in the stream"
export PARALLEL_STATE_DIR="$ROOT_TMP/state-mixed"
mkdir -p "$PARALLEL_STATE_DIR/runners/old" "$PARALLEL_STATE_DIR/runners/new"
printf '%s\n' '{"ts":"2026-11-24T10:00:00Z","mode":"fresh","session_id":"O","session_cost_usd":1.0}' \
  '{"ts":"2026-11-26T10:00:00Z","mode":"resume","session_id":"O","session_cost_usd":3.0}' > "$PARALLEL_STATE_DIR/runners/old/events.jsonl"
printf '%s\n' '{"ts":"2026-11-25T10:00:00Z","mode":"fresh","session_id":"N","session_cost_usd":0.5}' > "$PARALLEL_STATE_DIR/runners/new/events.jsonl"
printf '%s\n' '{"schema":"opa.event/1","ts":"2026-11-25T10:00:00Z","type":"runner.call","runner":"new","mode":"fresh","cost_delta_usd":0.5}' > "$PARALLEL_STATE_DIR/events.v1.jsonl"
run bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
r = json.load(sys.stdin)
t = r["totals"]
assert r["source"] == "mixed" and t["calls"] == 3 and abs(t["cost_usd"] - 3.5) < 1e-9, r
' || fail "older-file records dropped or doubled: $OUT"
ok

CASE="report: a wrong-typed or free-text stream line neither crashes the report nor reaches it"
export PARALLEL_STATE_DIR="$ROOT_TMP/state-badline"
mkdir -p "$PARALLEL_STATE_DIR"
printf '%s\n' '{"schema":"opa.event/1","ts":"2026-11-26T00:00:00Z","type":"runner.call","lane_id":["x"],"cost_delta_usd":1}' \
  '{"schema":"opa.event/1","ts":"2026-11-26T00:00:00Z","type":"runner.denial","shape":{"a":1}}' \
  '{"schema":"opa.event/1","ts":"2026-11-26T00:00:00Z","type":"runner.denial","shape":"rm -rf /home/SEKRET"}' \
  '{"schema":"opa.event/1","ts":"/home/SEKRET-path","type":"runner.call"}' > "$PARALLEL_STATE_DIR/events.v1.jsonl"
run bash "$RUNNER" report --json
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -Eq 'SEKRET|/home/' && fail "free text reached the report: $OUT"
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
r = json.load(sys.stdin)
assert r["totals"]["calls"] == 1 and [d["date"] for d in r["days"]] == ["2026-11-26"], r
' || fail "bad lines handled wrongly: $OUT"
ok

CASE="skill: section 10 never tells an accepted lane to sync"
grep -q 'before review, never after an accept' "$PLUGIN_ROOT/skills/orchestrate-parallel-agents/SKILL.md" || fail "the rebase-early line is unqualified"
ok

cd "$PLUGIN_ROOT"
export PARALLEL_STATE_DIR="$ROOT_TMP/state-runner"

CASE="runner: status lists every runner"
run bash "$RUNNER" status
assert_match "$OUT" 'w1'

# ── the reference gate wrapper, used as a real gate ─────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-gatewrap"
G="$(new_repo gatewrap-repo)"
mkdir -p "$G/.claude"
GW="$ROOT_TMP/gate-wrapper.sh"
# Same script, with checks that fail on demand: "wob" fails once, then passes.
"$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" - "$PLUGIN_ROOT/skills/orchestrate-parallel-agents/references/gate-wrapper.sh.example" "$GW" "$ROOT_TMP" <<'PYEOF'
import re, sys
src, dst, tmp = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(src, encoding="utf-8").read()
checks = ('CHECKS=(\n  "good|true"\n  "wob|test -e %s/wob-ran || { touch %s/wob-ran; exit 1; }"\n'
          '  "bad|test ! -e %s/bad-on"\n)' % (tmp, tmp, tmp))
s, n = re.subn(r"CHECKS=\(\n.*?\n\)", lambda m: checks, s, count=1, flags=re.S)
assert n == 1, "CHECKS block not found in the example"
open(dst, "w", encoding="utf-8", newline="\n").write(s)
PYEOF
printf '{"pipeline": {"parallel": {"gate_command": "bash %s", "rerun_check_command": "bash %s {check}"}}}\n' "$GW" "$GW" > "$G/.claude/project.json"
LG="$(mk_lane "$G" gw1)"
add_commit "$LG" g.txt g

CASE="gate wrapper: a check that fails once is named, rerun alone, and the lane lands"
rm -f "$ROOT_TMP/wob-ran" "$ROOT_TMP/bad-on"
run bash -c "cd '$G' && bash '$MQ' land lane/gw1 --dry-run"
expect_rc "$RC" 0 "$OUT"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"flake":"flake:wob"' || fail "wrapper flake not rerun: $(tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl")"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.logs/lane-gw1-1.log" | grep -qx 'merge-queue-gate-complete: failed=1' || fail "sentinel is not the last line"
grep -q "^== check good: exit 0 in [0-9]*s$" "$PARALLEL_STATE_DIR/merge-queue.logs/lane-gw1-1.log" || fail "no per-check time"
ok

CASE="gate wrapper: two failing checks are both named and the landing fails without a rerun"
rm -f "$ROOT_TMP/wob-ran"; touch "$ROOT_TMP/bad-on"
run bash -c "cd '$G' && bash '$MQ' land lane/gw1 --dry-run"
expect_rc "$RC" 4 "$OUT"
L2="$(ls -t "$PARALLEL_STATE_DIR"/merge-queue.logs/lane-gw1-*.log | head -1)"
grep -q '^merge-queue-failed-check: wob$' "$L2" && grep -q '^merge-queue-failed-check: bad$' "$L2" || fail "both failures not named: $(cat "$L2")"
tail -1 "$L2" | grep -qx 'merge-queue-gate-complete: failed=2' || fail "sentinel count wrong: $(tail -1 "$L2")"
rm -f "$ROOT_TMP/bad-on" "$ROOT_TMP/wob-ran"
ok

# ── TASKS.md lane rows: lanes.sh create adds one, merge-queue.sh ticks it ────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-rows"
RW="$(new_repo rows)"
printf '# T\n\n## Active / Pending\n\n- [ ] existing\n\n## Done\n' > "$RW/TASKS.md"

CASE="lanes create: adds one active TASKS.md row naming the brief, and not twice for one lane"
run bash -c "cd '$RW' && bash '$LANES' create ra --no-setup --brief plans/ra-brief.md"
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[~\] lane: ra .* plans/ra-brief.md _started_at: ' "$RW/TASKS.md" || fail "no active row: $(cat "$RW/TASKS.md")"
bash "$PLUGIN_ROOT/scripts/close-tasks.sh" add --file "$RW/TASKS.md" --state active --unless "lane: ra " --text "lane: ra again" >/dev/null
[ "$(grep -c 'lane: ra' "$RW/TASKS.md")" -eq 1 ] || fail "row duplicated: $(cat "$RW/TASKS.md")"
grep -q '^- \[ \] existing$' "$RW/TASKS.md" || fail "an existing row changed"
ok

CASE="lanes create: no brief says so; --no-task-row adds nothing"
run bash -c "cd '$RW' && bash '$LANES' create rb --no-setup"
expect_rc "$RC" 0 "$OUT"
grep -q 'lane: rb .* no brief' "$RW/TASKS.md" || fail "no 'no brief' row: $(cat "$RW/TASKS.md")"
run bash -c "cd '$RW' && bash '$LANES' create rc --no-setup --no-task-row"
expect_rc "$RC" 0 "$OUT"
grep -q 'lane: rc' "$RW/TASKS.md" && fail "--no-task-row still added a row"
ok

CASE="lanes create: pipeline.tasks.lane_rows false adds nothing"
mkdir -p "$RW/.claude"; printf '{"pipeline":{"tasks":{"lane_rows":false}}}\n' > "$RW/.claude/project.json"
run bash -c "cd '$RW' && bash '$LANES' create rd --no-setup"
expect_rc "$RC" 0 "$OUT"
grep -q 'lane: rd' "$RW/TASKS.md" && fail "lane_rows false still added a row"
rm -f "$RW/.claude/project.json"
ok

CASE="lanes create: no TASKS.md means no row and no TASKS.md created"
NT="$(new_repo notasks)"
run bash -c "cd '$NT' && bash '$LANES' create re --no-setup"
expect_rc "$RC" 0 "$OUT"
[ ! -e "$NT/TASKS.md" ] || fail "TASKS.md was created"
ok

CASE="merge-queue: a landing ticks the lane's row; other rows stay; --no-task-row leaves it"
LA="$(cd "$RW" && bash "$LANES" list | awk -F'\t' '$1=="ra"{print $3}')"
lane_commit "$LA" ra.txt ra
run bash -c "cd '$RW' && bash '$MQ' land lane/ra --test-cmd 'sh test.sh'"
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[x\] lane: ra ' "$RW/TASKS.md" || fail "row not ticked: $(cat "$RW/TASKS.md")"
grep -q '^- \[~\] lane: rb ' "$RW/TASKS.md" || fail "an unrelated lane row changed"
ls "$RW"/.lane-rows.* >/dev/null 2>&1 && fail "temp ids file left behind"
LB="$(cd "$RW" && bash "$LANES" list | awk -F'\t' '$1=="rb"{print $3}')"
lane_commit "$LB" rb.txt rb
run bash -c "cd '$RW' && bash '$MQ' land lane/rb --test-cmd 'sh test.sh' --no-task-row"
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[~\] lane: rb ' "$RW/TASKS.md" || fail "--no-task-row still ticked: $(cat "$RW/TASKS.md")"
ok

# ── runner.sh check-allowlist ───────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-ca"
CA="$(new_repo ca)"
mkdir -p "$CA/.claude"

CASE="check-allowlist: a clean list exits 0 and a never-matching pattern exits 2 with today's message"
run bash -c "cd '$CA' && bash '$RUNNER' check-allowlist 'Read,Bash(git status:*)'"
expect_rc "$RC" 0 "$OUT"
run bash -c "cd '$CA' && bash '$RUNNER' check-allowlist 'Read,Bash(tools/:*)'"
expect_rc "$RC" 2 "$OUT"
printf '%s' "$OUT" | grep -q "allowlist entries that can never match" || fail "message changed: $OUT"
printf '%s' "$OUT" | grep -q 'Bash(tools/:\*)' || fail "the pattern is not named: $OUT"
ok

CASE="check-allowlist: no argument reads the configured allowed_tools; nothing configured exits 0; no state written"
run env -u CLAUDE_PROJECT_DIR bash -c "cd '$CA' && bash '$RUNNER' check-allowlist"
expect_rc "$RC" 0 "$OUT"
printf '{"pipeline":{"parallel":{"runner":{"allowed_tools":["Read","Bash(tools/:*)"]}}}}\n' > "$CA/.claude/project.json"
run env -u CLAUDE_PROJECT_DIR bash -c "cd '$CA' && bash '$RUNNER' check-allowlist"
expect_rc "$RC" 2 "$OUT"
printf '{"pipeline":{"parallel":{"runner":{"allowed_tools":"Read,Bash(git log:*)"}}}}\n' > "$CA/.claude/project.json"
run env -u CLAUDE_PROJECT_DIR bash -c "cd '$CA' && bash '$RUNNER' check-allowlist"
expect_rc "$RC" 0 "$OUT"
[ ! -e "$PARALLEL_STATE_DIR/runners" ] || fail "check-allowlist wrote runner state"
ok

# ── lanes.sh doctor ─────────────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-doctor"
# doc_repo <name> <project.json body>: a repo whose project.json is the body.
doc_repo() {
  local d; d="$(new_repo "$1")"
  mkdir -p "$d/.claude"; printf '%s\n' "$2" > "$d/.claude/project.json"
  printf '%s' "$d"
}
doc_leftovers() {  # fails when doctor left a lane, branch, worktree, TASKS row or event
  git -C "$1" show-ref --verify --quiet refs/heads/lane/onboard-trial && fail "branch left behind"
  [ "$(git -C "$1" worktree list | wc -l)" -eq 1 ] || fail "worktree left behind: $(git -C "$1" worktree list)"
  [ ! -e "$1.lanes/onboard-trial" ] || fail "lane folder left behind"
  [ ! -f "$1/TASKS.md" ] || ! grep -q onboard-trial "$1/TASKS.md" || fail "TASKS.md row left behind"
  [ ! -e "$PARALLEL_STATE_DIR/events.v1.jsonl" ] || fail "doctor wrote an event"
  return 0
}

CASE="doctor: a repo that passes every check exits 0, one line per check, a closing count, nothing left behind"
D1="$(doc_repo dr1 '{"test":{"unit":"true"},"pipeline":{"parallel":{"lane_setup":"echo built","runner":{"allowed_tools":["Read","Bash(git status:*)"]}}}}')"
printf '# T\n\n## Active / Pending\n\n- [ ] existing\n' > "$D1/TASKS.md"; git -C "$D1" add TASKS.md; git -C "$D1" commit -q -m tasks
run bash -c "cd '$D1' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
for c in worktree-create setup tests allowlist hooks leases loop; do
  printf '%s\n' "$OUT" | grep -q "^doctor: $c " || fail "no $c line: $OUT"
done
printf '%s\n' "$OUT" | grep -q '^doctor: setup ok ' || fail "setup not ok: $OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: tests ok ' || fail "tests not ok: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=0 warn=0' || fail "closing line: $OUT"
[ "$(printf '%s\n' "$OUT" | grep -c '^doctor: ')" -eq 7 ] || fail "not one line per check: $OUT"
doc_leftovers "$D1"
ok

CASE="doctor: a plain create writes an event, so the no-event assertions above and below prove the switch"
run bash -c "cd '$D1' && bash '$LANES' create ev-control --no-setup --no-task-row"
expect_rc "$RC" 0 "$OUT"
[ -s "$PARALLEL_STATE_DIR/events.v1.jsonl" ] || fail "a plain create wrote no event; the no-event assertion proves nothing"
run bash -c "cd '$D1' && bash '$LANES' remove ev-control --force"
rm -f "$PARALLEL_STATE_DIR/events.v1.jsonl"
ok

CASE="doctor: lane_setup that always fails is retried and fails the check, exit 1"
D2="$(doc_repo dr2 '{"pipeline":{"parallel":{"lane_setup":"exit 7","lane_setup_retries":2}}}')"
run bash -c "cd '$D2' && bash '$LANES' doctor"
expect_rc "$RC" 1 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: setup fail .*exit 7) after 3 attempt' || fail "setup line: $OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: tests skip ' || fail "tests should skip after a failed setup: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=1 warn=0' || fail "closing line: $OUT"
doc_leftovers "$D2"
ok

CASE="doctor: a test command under the threshold is ok and over it warns, naming the split"
D3="$(doc_repo dr3 '{"pipeline":{"parallel":{"fast_test_command":"sleep 2"}}}')"
run bash -c "cd '$D3' && bash '$LANES' doctor --threshold-min 1"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: tests ok ' || fail "under: $OUT"
run bash -c "cd '$D3' && bash '$LANES' doctor --threshold-min 0.01"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: tests warn .*gate_command' || fail "over: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=0 warn=1' || fail "closing line: $OUT"
doc_leftovers "$D3"
ok

CASE="doctor: a failing test command in the fresh lane fails the check; fast_test_command wins over test.unit"
D4="$(doc_repo dr4 '{"test":{"unit":"true"},"pipeline":{"parallel":{"fast_test_command":"echo missing input >&2; exit 1"}}}')"
run bash -c "cd '$D4' && bash '$LANES' doctor"
expect_rc "$RC" 1 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: tests fail .*missing input' || fail "tests line: $OUT"
ok

CASE="doctor: a never-matching allowlist pattern fails the allowlist check"
D5="$(doc_repo dr5 '{"pipeline":{"parallel":{"runner":{"allowed_tools":["Read","Bash(tools/:*)"]}}}}')"
run bash -c "cd '$D5' && bash '$LANES' doctor"
expect_rc "$RC" 1 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: allowlist fail .*Bash(tools/:\*)' || fail "allowlist line: $OUT"
ok

CASE="doctor: every hook kind is detected and none is run (each writes a marker that stays absent)"
D6="$(doc_repo dr6 '{}')"
mkdir -p "$D6/.husky"
printf '#!/bin/sh\ntouch "%s/marker-husky"\n' "$ROOT_TMP" > "$D6/.husky/pre-commit"
printf 'repos: []\n' > "$D6/.pre-commit-config.yaml"
printf '#!/bin/sh\ntouch "%s/marker-gitprecommit"\n' "$ROOT_TMP" > "$D6/.git/hooks/pre-commit"; chmod +x "$D6/.git/hooks/pre-commit"
printf '#!/bin/sh\ntouch "%s/marker-postcheckout"\n' "$ROOT_TMP" > "$D6/.git/hooks/post-checkout"; chmod +x "$D6/.git/hooks/post-checkout"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"touch %s/marker-settings; echo git commit"}]}]}}\n' "$ROOT_TMP" > "$D6/.claude/settings.json"
rm -f "$ROOT_TMP"/marker-*
run bash -c "cd '$D6' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
H="$(printf '%s\n' "$OUT" | grep '^doctor: hooks ')"
for k in 'PreToolUse hook on git commit' 'pre-commit git hook' '.husky/' '.pre-commit-config.yaml'; do
  printf '%s' "$H" | grep -qF "$k" || fail "hook kind '$k' not reported: $H"
done
printf '%s' "$H" | grep -q '^doctor: hooks warn ' || fail "hooks should warn: $H"
ls "$ROOT_TMP"/marker-* >/dev/null 2>&1 && fail "a project hook ran: $(ls "$ROOT_TMP"/marker-*)"
doc_leftovers "$D6"
ok

CASE="doctor: a sample git hook is not a commit hook; no hooks reads ok"
D7="$(doc_repo dr7 '{}')"
printf '#!/bin/sh\n' > "$D7/.git/hooks/pre-commit.sample"
run bash -c "cd '$D7' && bash '$LANES' doctor"
printf '%s\n' "$OUT" | grep -q '^doctor: hooks ok ' || fail "hooks line: $OUT"
ok

CASE="doctor: a WorktreeCreate hook is a warning on worktree-create and the hook is not run"
D8="$(doc_repo dr8 '{}')"
printf '{"hooks":{"WorktreeCreate":[{"hooks":[{"type":"command","command":"touch %s/marker-wtc"}]}]}}\n' "$ROOT_TMP" > "$D8/.claude/settings.json"
rm -f "$ROOT_TMP"/marker-wtc
run bash -c "cd '$D8' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: worktree-create warn .*\.worktreeinclude' || fail "worktree-create line: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=0 warn=1' || fail "closing line: $OUT"
[ ! -e "$ROOT_TMP/marker-wtc" ] || fail "the WorktreeCreate hook ran"
ok

CASE="doctor: compose ports and a DATABASE_URL key become lease suggestions; an unreadable compose file skips"
D9="$(doc_repo dr9 '{}')"
printf 'services:\n  db:\n    image: postgres\n    ports:\n      - "5432:5432"\n      - 127.0.0.1:6379:6379 # cache\n      - "9000"\n  web:\n    ports: ["8080:80"]\n' > "$D9/docker-compose.yml"
printf 'FOO=1\nDATABASE_URL=postgres://localhost/app\n' > "$D9/.env.example"
run bash -c "cd '$D9' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
L="$(printf '%s\n' "$OUT" | grep '^doctor: leases ')"
printf '%s' "$L" | grep -q '^doctor: leases ok .*port-5432 port-6379 database' || fail "leases line: $L"
printf '%s' "$L" | grep -q '1 compose entries not read' || fail "the inline ports list should be reported unread: $L"
DA="$(doc_repo dra '{}')"
printf 'services:\n  web:\n    ports:\n      - target: 80\n        published: 8080\n' > "$DA/compose.yaml"
run bash -c "cd '$DA' && bash '$LANES' doctor"
printf '%s\n' "$OUT" | grep -q '^doctor: leases skip ' || fail "an unreadable compose file should skip: $OUT"
ok

CASE="doctor: a leftover trial lane with no unlanded commits is replaced; one with commits is a fail and is kept"
DB="$(doc_repo drb '{}')"
bash -c "cd '$DB' && bash '$LANES' create onboard-trial --no-setup --no-task-row" >/dev/null
run bash -c "cd '$DB' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: worktree-create ok ' || fail "leftover not replaced: $OUT"
git -C "$DB" show-ref --verify --quiet refs/heads/lane/onboard-trial && fail "branch left behind"
LT="$(cd "$DB" && bash "$LANES" create onboard-trial --no-setup --no-task-row | sed -n 's/.*path=//p')"
lane_commit "$LT" keep.txt keep
run bash -c "cd '$DB' && bash '$LANES' doctor"
expect_rc "$RC" 1 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: worktree-create fail .*1 commit' || fail "leftover with commits: $OUT"
[ -f "$LT/keep.txt" ] || fail "the leftover lane's work was removed"
run bash -c "cd '$DB' && bash '$LANES' remove onboard-trial --force"
ok

CASE="doctor: --keep leaves the trial lane in place"
DC="$(doc_repo drc '{}')"
run bash -c "cd '$DC' && bash '$LANES' doctor --keep"
expect_rc "$RC" 0 "$OUT"
git -C "$DC" show-ref --verify --quiet refs/heads/lane/onboard-trial || fail "--keep removed the lane"
run bash -c "cd '$DC' && bash '$LANES' remove onboard-trial --force"
ok

CASE="doctor: a repo with no commits skips the lane checks and still reports the rest"
DD="$ROOT_TMP/drd"; mkdir -p "$DD"; git -C "$DD" init -q -b main
run bash -c "cd '$DD' && bash '$LANES' doctor"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: worktree-create skip .*no commits' || fail "no skip: $OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: setup skip ' || fail "setup should skip: $OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: hooks ' || fail "hooks line missing: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=0 warn=0' || fail "closing line: $OUT"
ok

CASE="doctor: --threshold-min refuses a non-number"
run bash -c "cd '$D1' && bash '$LANES' doctor --threshold-min soon"
expect_rc "$RC" 2 "$OUT"
ok

# ── loop-runner.sh --lane / cron-line, and the loop doctor check ────────────
LOOP="$PLUGIN_ROOT/scripts/loop-runner.sh"
FAKELOOP="$ROOT_TMP/fakeloop"
cat > "$FAKELOOP" <<'EOF'
#!/usr/bin/env bash
# Fake claude for item mode: logs argv + stdin; for a runner prompt it commits in its cwd.
#   FAKE_LOOP_MODE=none        commit nothing (a run that did not end green)
#   FAKE_LOOP_FAIL_MATCH=TEXT  commit nothing when the prompt contains TEXT
#   FAKE_LOOP_ASK=1            write a question file at the path the prompt names
#   FAKE_LOOP_HANG=FILE        touch FILE, then wait for FILE.stop
if [ "${1:-}" = "--help" ]; then
  printf '  --permission-prompts <target>\n  --exclude-dynamic-system-prompt-sections\n  --tools <tools...>\n  --strict-mcp-config\n'
  exit 0
fi
stdin="$(cat)"
printf '%s PROMPT: %s' "$*" "$stdin" | tr '\n' ' ' >> "$FAKE_LOG"; echo >> "$FAKE_LOG"
result='{"type":"result","subtype":"success","is_error":false,"session_id":"loop-%s","num_turns":1,"total_cost_usd":0.01,"result":"done","permission_denials":[],"usage":{"input_tokens":5,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":10,"iterations":[{"input_tokens":5,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0,"output_tokens":10}]}}\n'
case "$stdin" in *"Take exactly one task"*) ;; *) printf "$result" "$$"; exit 0 ;; esac
mode="${FAKE_LOOP_MODE:-commit}"
if [ -n "${FAKE_LOOP_FAIL_MATCH:-}" ]; then case "$stdin" in *"$FAKE_LOOP_FAIL_MATCH"*) mode=none ;; esac; fi
if [ -n "${FAKE_LOOP_ASK:-}" ]; then
  qf="$(printf '%s' "$stdin" | sed -n 's/.*write the question to \(.*\.md\) and stop.*/\1/p')"
  printf 'Which database should this use?\n' > "$qf"
fi
if [ -n "${FAKE_LOOP_HANG:-}" ]; then
  : > "$FAKE_LOOP_HANG"
  while [ ! -f "$FAKE_LOOP_HANG.stop" ]; do sleep 0.1; done
  mode=none
fi
if [ "$mode" = commit ]; then
  f="work-$(printf '%s' "$stdin" | cksum | cut -d' ' -f1).txt"
  echo done > "$f"
  git add -A -- . ':!TASKS.md' ':!.claude' && git commit -q -m "work $f"
fi
printf "$result" "$$"
EOF
chmod +x "$FAKELOOP"

# loop_repo <name> [project.json body] <TASKS.md rows...>: a repo whose gate passes, with TASKS.md tracked.
loop_repo() {
  local d cfg="$2"; d="$(new_repo "$1")"; shift 2
  mkdir -p "$d/.claude"
  printf '%s\n' "$cfg" > "$d/.claude/project.json"
  printf '## Active / Pending\n' > "$d/TASKS.md"
  for row in "$@"; do printf '%s\n' "$row" >> "$d/TASKS.md"; done
  printf '\n## Done\n' >> "$d/TASKS.md"
  git -C "$d" add TASKS.md && git -C "$d" commit -q -m rows
  printf '%s' "$d"
}
LOOP_CFG='{"pipeline":{"parallel":{"gate_command":"sh test.sh","runner":{"allowed_tools":"Read,Edit"}}}}'
# run_loop <repo> [ENV=VALUE...]: one item-mode run against that repo, with the fake claude.
run_loop() {
  local r="$1"; shift
  run env PARALLEL_STATE_DIR="$r/.claude/parallel" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$r/.claude/fake.log" "$@" \
    bash -c "cd '$r' && bash '$LOOP' --lane"
}
loop_state() { printf '%s' "$1/.claude/parallel"; }
loop_ticks() { grep -c '"type":"loop.tick"' "$(loop_state "$1")/events.v1.jsonl" 2>/dev/null || true; }
runner_calls() { grep -c 'Take exactly one task' "$1/.claude/fake.log" 2>/dev/null || true; }

CASE="loop-runner --lane: two rows land as two commits; nothing is left behind, one loop.tick, both rows [x]; origin is untouched"
LR="$(loop_repo loop1 "$LOOP_CFG" '- [ ] (P1) First row' '- [ ] (P2) Second row')"
git init -q --bare -b main "$ROOT_TMP/loop1-origin.git"
git -C "$LR" remote add origin "$ROOT_TMP/loop1-origin.git"
git -C "$LR" push -q origin main
origin_before="$(git -C "$ROOT_TMP/loop1-origin.git" for-each-ref)"
base_count="$(git -C "$LR" rev-list --count main)"
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
[ "$(git -C "$LR" rev-list --count main)" -eq $((base_count + 2)) ] || fail "target should advance by exactly two commits: $OUT"
[ "$(git -C "$LR" rev-list --merges --count main)" -eq 0 ] || fail "a merge commit reached the target"
git -C "$LR" log --format=%s main | head -2 | grep -vq '^work ' && fail "a commit on the target is not a lane commit"
[ "$(git -C "$ROOT_TMP/loop1-origin.git" for-each-ref)" = "$origin_before" ] || fail "origin moved: nothing may push"
[ "$(git -C "$LR" worktree list | wc -l)" -eq 1 ] || fail "a lane worktree was left: $(git -C "$LR" worktree list)"
[ -z "$(git -C "$LR" for-each-ref refs/heads/lane)" ] || fail "a lane branch was left"
[ -z "$(PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" list)" ] || fail "a lease was left behind"
[ "$(loop_ticks "$LR")" -eq 1 ] || fail "want one loop.tick event, got $(loop_ticks "$LR")"
[ "$(grep -c '^- \[x\]' "$LR/TASKS.md")" -eq 2 ] || fail "both rows should be [x]: $(cat "$LR/TASKS.md")"
sed -n '/^## Done/,$p' "$LR/TASKS.md" | grep -q 'First row' || fail "First row is not under ## Done"
[ "$(runner_calls "$LR")" -eq 2 ] || fail "want two fresh runner calls, got $(runner_calls "$LR")"
[ -z "$(git -C "$LR" status --porcelain -- . ':!TASKS.md')" ] || fail "the main tree holds stray changes"
ok

CASE="loop-runner --lane: the runner argv carries Skill and Agent, and the prompt has the no-git-writes guard and the final restore/add/commit"
L1="$(sed -n 1p "$LR/.claude/fake.log")"
printf '%s' "$L1" | grep -q -- '--tools Bash,Read,Edit,Write,Glob,Grep,Skill,Agent,TodoWrite --strict-mcp-config' || fail "tool set: $L1"
printf '%s' "$L1" | grep -q -- '--allowed-tools Read,Edit,Skill,Agent,Bash(git add:\*),Bash(git commit:\*),Bash(git restore:\*)' || fail "allowlist: $L1"
printf '%s' "$L1" | grep -qF 'GIT: never run a git command that writes — no stash, commit, checkout, switch, reset, restore, rebase, merge, clean, or branch creation.' || fail "guard sentence missing: $L1"
printf '%s' "$L1" | grep -qF 'git restore -- TASKS.md' || fail "git restore -- TASKS.md missing: $L1"
printf '%s' "$L1" | grep -qF "git add -A -- . ':!TASKS.md' ':!.claude'" || fail "add pathspec missing: $L1"
printf '%s' "$L1" | grep -qF 'Task: (P1) First row' || fail "row text missing: $L1"
ls "$(loop_state "$LR")"/loop-prompt-* >/dev/null 2>&1 && fail "a generated prompt file was left behind"
ok

CASE="loop-runner --lane: a run with no commit is counted, the row stays open, and at max_row_failures it is parked _manual_"
LR="$(loop_repo loop2 "$LOOP_CFG" '- [ ] (P1) Only row')"
run_loop "$LR" FAKE_LOOP_MODE=none
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[ \] (P1) Only row$' "$LR/TASKS.md" || fail "row should be back to open and untagged: $(cat "$LR/TASKS.md")"
[ "$(cat "$(loop_state "$LR")/loop-failures.tsv")" = "$(printf 'only-row\t1')" ] || fail "failure count: $(cat "$(loop_state "$LR")/loop-failures.tsv")"
run_loop "$LR" FAKE_LOOP_MODE=none
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[ \] (P1) Only row .*_manual_$' "$LR/TASKS.md" || fail "row should be parked _manual_: $(cat "$LR/TASKS.md")"
[ "$(cat "$(loop_state "$LR")/loop-failures.tsv")" = "$(printf 'only-row\t2')" ] || fail "second failure count"
calls="$(runner_calls "$LR")"
run_loop "$LR" FAKE_LOOP_MODE=none
expect_rc "$RC" 0 "$OUT"
[ "$(runner_calls "$LR")" -eq "$calls" ] || fail "a parked row must not start another runner"
[ "$(git -C "$LR" rev-list --count main)" -eq 2 ] || fail "nothing should have landed"
ok

CASE="loop-runner --lane: a held merge lease (exit 3) is retried next run with no failure count, reusing the committed lane"
LR="$(loop_repo loop3 "$LOOP_CFG" '- [ ] (P1) Only row')"
PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" acquire merge-queue --holder other --ttl 600 >/dev/null
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[ \] (P1) Only row$' "$LR/TASKS.md" || fail "row should be open again: $(cat "$LR/TASKS.md")"
[ ! -s "$(loop_state "$LR")/loop-failures.tsv" ] || fail "a held lease must not count a failure: $(cat "$(loop_state "$LR")/loop-failures.tsv")"
git -C "$LR" show-ref --verify --quiet refs/heads/lane/loop-only-row-1 || fail "the committed lane should stay"
[ "$(git -C "$LR" rev-list --count main)" -eq 2 ] || fail "nothing should have landed"
PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" release merge-queue --holder other >/dev/null
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
[ "$(git -C "$LR" rev-list --count main)" -eq 3 ] || fail "the retry should land: $OUT"
[ "$(runner_calls "$LR")" -eq 1 ] || fail "the retry must reuse the lane, not start a second runner (calls: $(runner_calls "$LR"))"
grep -q '^- \[x\] (P1) Only row' "$LR/TASKS.md" || fail "row should be [x]: $(cat "$LR/TASKS.md")"
ok

CASE="loop-runner --lane: a held orchestrator lease exits 0 after recording loop.tick, and touches nothing"
LR="$(loop_repo loop4 "$LOOP_CFG" '- [ ] (P1) Only row')"
cp "$LR/TASKS.md" "$LR/TASKS.before"
PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" acquire orchestrator --holder human --ttl 600 >/dev/null
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
[ "$(loop_ticks "$LR")" -eq 1 ] || fail "want one loop.tick, got $(loop_ticks "$LR")"
[ ! -e "$LR/.claude/fake.log" ] || fail "a runner started despite the held lease"
cmp -s "$LR/TASKS.md" "$LR/TASKS.before" || fail "TASKS.md changed"
PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" list | grep -q '^orchestrator.human' || fail "the human's lease was disturbed"
ok

CASE="loop-runner --lane: a run killed mid-loop still releases the orchestrator lease (EXIT trap)"
LR="$(loop_repo loop5 "$LOOP_CFG" '- [ ] (P1) Only row')"
hang="$LR/hang.marker"
env PARALLEL_STATE_DIR="$(loop_state "$LR")" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$LR/.claude/fake.log" FAKE_LOOP_HANG="$hang" \
  bash -c "cd '$LR' && exec bash '$LOOP' --lane" >"$LR/loop.out" 2>&1 &
LP=$!
for _ in $(seq 1 300); do [ -f "$hang" ] && break; sleep 0.1; done
[ -f "$hang" ] || { kill "$LP" 2>/dev/null || true; fail "the fake runner never started: $(cat "$LR/loop.out")"; }
PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" list | grep -q '^orchestrator.loop-runner' || fail "the loop should hold the lease while running"
kill -TERM "$LP"
: > "$hang.stop"
wait "$LP" || true
[ -z "$(PARALLEL_STATE_DIR="$(loop_state "$LR")" bash "$LEASE" list)" ] || fail "the lease survived a killed run"
ok

CASE="loop-runner: batch mode is unchanged -- --dry-run prints the same batch command, and --lane adds nothing to it"
BR="$(loop_repo loop6 "$LOOP_CFG" '- [ ] One' '- [ ] Two')"
run bash -c "cd '$BR' && bash '$LOOP' --queue 3 --dry-run"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | sed -n 1p | grep -qx '\[loop-runner\] batch-handoff: 2 pending; X=3; engine=claude (dry-run)' || fail "banner: $OUT"
printf '%s\n' "$OUT" | sed -n 2p | grep -q '^\[dry-run\] claude -p --allowed-tools Bash\\,Read\\,Write\\,Edit\\,Glob\\,Grep\\,Skill\\,TodoWrite\\,WebSearch\\,WebFetch ' || fail "command head: $OUT"
printf '%s\n' "$OUT" | sed -n 2p | tr -d '\\' | grep -q 'queue mode (--queue 3) over the pending TASKS.md backlog: process up to 3 pending items, then stop\.' || fail "prompt body: $OUT"
printf '%s\n' "$OUT" | sed -n 2p | tr -d '\\' | grep -q 'make NO git commits\.' || fail "prompt tail: $OUT"
printf '%s' "$OUT" | grep -q 'lane' && fail "batch mode mentions a lane: $OUT"
ok

CASE="loop-runner --lane: a question file becomes a _manual_ row once, and the overseer gets one line only when something changed"
LR="$(loop_repo loop7 '{"pipeline":{"loop":{"overseer":"orch-agent"},"parallel":{"gate_command":"sh test.sh","runner":{"allowed_tools":"Read,Edit"}}}}' '- [ ] (P1) Ask row')"
run_loop "$LR" FAKE_LOOP_ASK=1
expect_rc "$RC" 0 "$OUT"
grep -q '^- \[ \] Question from the unattended loop: Which database should this use? .*ask-row.md.* — _manual_$' "$LR/TASKS.md" || fail "question row: $(cat "$LR/TASKS.md")"
[ "$(grep -c 'Question from the unattended loop' "$LR/TASKS.md")" -eq 1 ] || fail "question row duplicated"
SEND="$(grep -- '--model haiku' "$LR/.claude/fake.log" | head -1)"
printf '%s' "$SEND" | grep -q -- '--allowed-tools ToolSearch,SendMessage' || fail "overseer argv: $SEND"
printf '%s' "$SEND" | grep -qF 'Send orch-agent this exact text: loop: landed 1 (' || fail "overseer text: $SEND"
printf '%s' "$SEND" | grep -qF 'questions 1, next none' || fail "overseer summary: $SEND"
sends="$(grep -c -- '--model haiku' "$LR/.claude/fake.log")"
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
[ "$(grep -c -- '--model haiku' "$LR/.claude/fake.log")" -eq "$sends" ] || fail "a quiet run must send nothing"
ok

CASE="loop-runner --lane: a dead allowlist entry files a _manual_ row and exits 2 before taking any row"
LR="$(loop_repo loop8 '{"pipeline":{"parallel":{"gate_command":"sh test.sh","runner":{"allowed_tools":"Bash(scripts/:*)"}}}}' '- [ ] (P1) Only row')"
run_loop "$LR"
expect_rc "$RC" 2 "$OUT"
grep -q 'Fix the runner allowlist for the unattended loop.* — _manual_$' "$LR/TASKS.md" || fail "no _manual_ row: $(cat "$LR/TASKS.md")"
grep -q '^- \[ \] (P1) Only row$' "$LR/TASKS.md" || fail "the row must be untouched"
[ ! -e "$LR/.claude/fake.log" ] || fail "a runner started"
ok

# Where a process's working directory can be read (Linux, WSL), lanes.sh sweep-locks decides per worktree.
have_proc_cwd() { [ "$(uname -s 2>/dev/null)" = Linux ] && [ -d /proc/self ] && [ -r /proc/self/cwd ]; }
old_touch() { touch -d '2 hours ago' "$1" 2>/dev/null || touch -t 202001010000 "$1"; }

CASE="loop-runner --lane: the debris sweep removes a landed loop-* lane and a stale empty index.lock (hosts with /proc or pgrep); a fresh lock stays"
LR="$(loop_repo loop9 "$LOOP_CFG")"
(cd "$LR" && bash "$LANES" create loop-old-1 --no-task-row) >/dev/null
touch -d '2 hours ago' "$LR/.git/index.lock" 2>/dev/null || touch -t 202001010000 "$LR/.git/index.lock"
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
git -C "$LR" show-ref --verify --quiet refs/heads/lane/loop-old-1 && fail "the landed lane was not swept: $OUT"
if have_proc_cwd || command -v pgrep >/dev/null 2>&1; then
  [ ! -e "$LR/.git/index.lock" ] || fail "the stale lock was not removed: $OUT"
  printf '%s' "$OUT" | grep -q 'removed stale .*index.lock' || fail "the removal was not logged: $OUT"
else
  printf '%s' "$OUT" | grep -q 'index.lock is more than 10 minutes old' || fail "a lock should only warn without pgrep: $OUT"
fi
touch "$LR/.git/index.lock"
run_loop "$LR"
[ -e "$LR/.git/index.lock" ] || fail "a fresh lock must stay"
rm -f "$LR/.git/index.lock"
ok

CASE="loop-runner cron-line: prints one crontab line with the claude directory on PATH, --minute sets the minute, nothing is installed"
CR="$(loop_repo loop10 "$LOOP_CFG")"
mkdir -p "$ROOT_TMP/loopbin"; printf '#!/bin/sh\nexit 0\n' > "$ROOT_TMP/loopbin/claude"; chmod +x "$ROOT_TMP/loopbin/claude"
run env PATH="$ROOT_TMP/loopbin:$PATH" bash -c "cd '$CR' && bash '$LOOP' cron-line 2>/dev/null"
expect_rc "$RC" 0 "$OUT"
[ "$(printf '%s\n' "$OUT" | wc -l)" -eq 1 ] || fail "want one line: $OUT"
printf '%s' "$OUT" | grep -Eq '^17 \* \* \* \* cd .+ && PATH=.+loopbin:\$PATH bash .*loop-runner\.sh --lane >> \.claude/parallel/loop-cron\.log 2>&1$' || fail "line: $OUT"
run env PATH="$ROOT_TMP/loopbin:$PATH" bash -c "cd '$CR' && bash '$LOOP' cron-line --minute 5 2>/dev/null"
printf '%s' "$OUT" | grep -q '^5 \* \* \* \* ' || fail "minute: $OUT"
run env PATH="$ROOT_TMP/loopbin:$PATH" bash -c "cd '$CR' && bash '$LOOP' cron-line --minute 61"
expect_rc "$RC" 2 "$OUT"
ok

CASE="loop-runner cron-line: warns when gate_command is unset, and refuses (exit 2, no line) on a dead allowlist entry"
CR="$(loop_repo loop11 '{"pipeline":{"parallel":{"runner":{"allowed_tools":"Read,Edit"}}}}')"
run env PATH="$ROOT_TMP/loopbin:$PATH" bash -c "cd '$CR' && bash '$LOOP' cron-line"
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'warning: pipeline.parallel.gate_command is unset' || fail "no gate warning: $OUT"
CR="$(loop_repo loop12 '{"pipeline":{"parallel":{"gate_command":"true","runner":{"allowed_tools":"Bash(scripts/:*)"}}}}')"
run env PATH="$ROOT_TMP/loopbin:$PATH" bash -c "cd '$CR' && bash '$LOOP' cron-line"
expect_rc "$RC" 2 "$OUT"
printf '%s' "$OUT" | grep -q 'loop-cron.log' && fail "a line was printed despite the dead entry"
ok

CASE="loop-runner init-tick: writes .claude/tick.md and .claude/parallel/queue.md (with the table header) and touches nothing else"
IT="$(loop_repo loop13 "$LOOP_CFG")"
run bash -c "cd '$IT' && bash '$LOOP' init-tick"
expect_rc "$RC" 0 "$OUT"
[ -s "$IT/.claude/tick.md" ] || fail "no tick.md"
cmp -s "$IT/.claude/tick.md" "$PLUGIN_ROOT/skills/orchestrate-parallel-agents/references/tick-prompt.md" || fail "tick.md is not a copy of the template"
head -n 1 "$IT/.claude/parallel/queue.md" | grep -Eq '^\| lane \| row \| state \| starts when \| reviewer \| notes \| p \| starts \| serial \| needs \|$' || fail "queue.md header: $(cat "$IT/.claude/parallel/queue.md")"
grep -q '^```' "$IT/.claude/parallel/queue.md" && fail "queue.md kept the fence"
[ ! -e "$IT/.claude/parallel/leases.tsv" ] || fail "init-tick took a lease"
ok

CASE="loop-runner init-tick: refuses (exit 1, nothing written) when tick.md or queue.md already exists"
IT="$(loop_repo loop14 "$LOOP_CFG")"
printf 'mine
' > "$IT/.claude/tick.md"
run bash -c "cd '$IT' && bash '$LOOP' init-tick"
expect_rc "$RC" 1 "$OUT"
printf '%s' "$OUT" | grep -q 'already exists' || fail "no reason: $OUT"
[ "$(cat "$IT/.claude/tick.md")" = "mine" ] || fail "tick.md was overwritten"
[ ! -e "$IT/.claude/parallel/queue.md" ] || fail "queue.md written despite the refusal"
rm -f "$IT/.claude/tick.md"; mkdir -p "$IT/.claude/parallel"; printf 'q
' > "$IT/.claude/parallel/queue.md"
run bash -c "cd '$IT' && bash '$LOOP' init-tick"
expect_rc "$RC" 1 "$OUT"
[ ! -e "$IT/.claude/tick.md" ] || fail "tick.md written despite the refusal"
[ "$(cat "$IT/.claude/parallel/queue.md")" = "q" ] || fail "queue.md was overwritten"
ok

CASE="tick-prompt template: every close-tasks.sh, lanes.sh, merge-queue.sh, lease.sh, runner.sh and human-questions.sh subcommand it cites appears in that script's usage"
TICKT="$PLUGIN_ROOT/skills/orchestrate-parallel-agents/references/tick-prompt.md"
for sub in "close-tasks.sh next" "close-tasks.sh mark" "human-questions.sh add" "human-questions.sh list" "human-questions.sh due" "lanes.sh create" "merge-queue.sh land" "lease.sh acquire" "lease.sh release" "runner.sh start" "runner.sh resume" "runner.sh status" "runner.sh tick" "tick.sh pick" "tick.sh queue-columns"; do
  grep -q "scripts/$sub" "$TICKT" || fail "template does not cite $sub"
  script="${sub% *}"; word="${sub#* }"
  run bash "$PLUGIN_ROOT/scripts/$script"
  printf '%s' "$OUT" | grep -Eq "$script $word( |\$)" || fail "$script usage has no '$word': $OUT"
done
grep -o 'scripts/[a-z-]*\.sh [a-z-]*' "$TICKT" | sort -u | while read -r p w; do
  script="${p#scripts/}"
  case "$script" in close-tasks.sh|lanes.sh|merge-queue.sh|lease.sh|runner.sh|loop-runner.sh|human-questions.sh|tick.sh) ;; *) echo "unexpected script $script" >&2; exit 1 ;; esac
  [ -f "$PLUGIN_ROOT/$p" ] || { echo "missing $p" >&2; exit 1; }
done || fail "the template cites a script that does not exist"
ok

# loop_doctor <repo> <state> [ENV=VALUE...]: lanes.sh doctor against its own state dir.
loop_doctor() {
  local r="$1" st="$2"; shift 2
  run env PARALLEL_STATE_DIR="$st" "$@" bash -c "cd '$r' && bash '$LANES' doctor"
}
CASE="doctor loop: skip with no loop.tick ever; ok when recent; warn at 3 hours; fail on a loop-runner lease expired over an hour"
DL="$(doc_repo drl '{}')"
st="$ROOT_TMP/state-drl"; rm -rf "$st"; mkdir -p "$st"
loop_doctor "$DL" "$st"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: loop skip ' || fail "no tick should skip: $OUT"
PARALLEL_STATE_DIR="$st" bash "$RUNNER" tick --lanes-open 0 --needs-operator 0 >/dev/null
loop_doctor "$DL" "$st"
printf '%s\n' "$OUT" | grep -q '^doctor: loop ok ' || fail "a fresh tick should be ok: $OUT"
loop_doctor "$DL" "$st" LANES_NOW="$(( $(date +%s) + 4 * 3600 ))"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: loop warn ' || fail "a 4 hour old tick should warn: $OUT"
printf '%s\n' "$OUT" | tail -n 1 | grep -qx 'doctor-complete: fail=0 warn=1' || fail "closing line: $OUT"
printf 'orchestrator\tloop-runner\t%s\t%s\n' "$(( $(date +%s) - 7200 ))" "$(( $(date +%s) - 14000 ))" > "$st/leases.tsv"
loop_doctor "$DL" "$st"
expect_rc "$RC" 1 "$OUT"
printf '%s\n' "$OUT" | grep -q '^doctor: loop fail .*still held by loop-runner' || fail "a stuck lease should fail: $OUT"
printf 'orchestrator\thuman\t%s\t%s\n' "$(( $(date +%s) - 7200 ))" "$(( $(date +%s) - 14000 ))" > "$st/leases.tsv"
loop_doctor "$DL" "$st"
printf '%s\n' "$OUT" | grep -q '^doctor: loop fail' && fail "only a loop-runner hold is the loop's: $OUT"
ok


# ── tick.sh: off switch, lock, failure report, kicks ────────────────────────
TICK="$PLUGIN_ROOT/scripts/tick.sh"
TICK_CFG='{"pipeline":{"loop":{"tick_allowed_tools":"Read,Edit"},"parallel":{"gate_command":"sh test.sh"}}}'
# tick_repo <name> [project.json body]: a repo with a tick prompt and a tick allowlist.
tick_repo() {
  local d; d="$(loop_repo "$1" "${2:-$TICK_CFG}")"
  mkdir -p "$d/.claude/parallel"
  printf 'tick prompt\n' > "$d/.claude/tick.md"
  printf '%s' "$d"
}
# run_tick <repo> <subcommand> [ENV=VALUE...]: one tick.sh call against that repo, with the fake claude.
run_tick() {
  local r="$1" sub="$2"; shift 2
  run env -u CLAUDE_PROJECT_DIR PARALLEL_STATE_DIR="$r/.claude/parallel" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$r/.claude/fake.log" TICK_HOUR=2026010101 "$@" \
    bash -c "cd '$r' && bash '$TICK' $sub"
}
tick_runners() { find "$1/.claude/parallel/runners" -maxdepth 1 -name 'tick-*' 2>/dev/null | wc -l | tr -d ' '; }
tick_log_count() { grep -c " tick $2" "$1/.claude/parallel/tick.log" 2>/dev/null || true; }

CASE="tick pause: STOP present means no lock, no runner, exit 0 and one paused line per hour; resume removes it"
TK="$(tick_repo tick1)"
run_tick "$TK" "pause --reason maintenance"
expect_rc "$RC" 0 "$OUT"
grep -q '^reason: maintenance$' "$TK/.claude/parallel/STOP" || fail "STOP has no reason: $(cat "$TK/.claude/parallel/STOP")"
grep -q '^by: .' "$TK/.claude/parallel/STOP" || fail "STOP has no by line"
grep -q '^at: 20' "$TK/.claude/parallel/STOP" || fail "STOP has no at line"
grep -q '^all: no$' "$TK/.claude/parallel/STOP" || fail "STOP all line"
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
[ ! -e "$TK/.claude/parallel/tick.lock.d" ] || fail "a paused run took the lock"
[ "$(tick_runners "$TK")" = 0 ] || fail "a paused run started a runner"
[ "$(tick_log_count "$TK" paused)" = 1 ] || fail "expected one paused line: $(cat "$TK/.claude/parallel/tick.log")"
grep -q 'paused: maintenance' "$TK/.claude/parallel/tick.log" || fail "paused line lacks the reason"
run_tick "$TK" run TICK_HOUR=2026010102
[ "$(tick_log_count "$TK" paused)" = 2 ] || fail "a new hour should log paused again"
run_tick "$TK" status
printf '%s\n' "$OUT" | sed -n 1p | grep -q '^PAUSED since 20.* by .*: maintenance$' || fail "status first line: $OUT"
run_tick "$TK" "status --json"
printf '%s' "$OUT" | grep -q '"paused": true' || fail "status --json: $OUT"
run_tick "$TK" resume
[ ! -e "$TK/.claude/parallel/STOP" ] || fail "resume left the STOP file"
grep -q ' tick resume by=' "$TK/.claude/parallel/tick.log" || fail "resume was not logged"
run_tick "$TK" status
if printf '%s\n' "$OUT" | grep -q '^PAUSED'; then fail "status still says PAUSED after resume: $OUT"; fi
ok

CASE="tick run: a live lock holder makes the run a no-op; a dead holder's lock is reaped and the tick runs"
TK="$(tick_repo tick2)"
mkdir -p "$TK/.claude/parallel/tick.lock.d"
sleep 30 & holder=$!
printf '%s\n' "$holder" > "$TK/.claude/parallel/tick.lock.d/pid"
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
[ "$(tick_runners "$TK")" = 0 ] || fail "a busy run started a runner"
[ "$(tick_log_count "$TK" busy)" = 1 ] || fail "expected a busy line: $(cat "$TK/.claude/parallel/tick.log")"
[ "$(cat "$TK/.claude/parallel/tick.lock.d/pid")" = "$holder" ] || fail "the live holder's lock was touched"
kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
grep -q 'reaped a dead holder' "$TK/.claude/parallel/tick.log" || fail "no reap line: $(cat "$TK/.claude/parallel/tick.log")"
[ "$(tick_runners "$TK")" = 1 ] || fail "the tick did not run after the reap"
[ ! -e "$TK/.claude/parallel/tick.lock.d" ] || fail "the lock outlived the run"
[ -z "$(find "$TK/.claude/parallel" -maxdepth 1 -name 'tick.lock.d.stale.*')" ] || fail "the renamed stale lock was left behind"
[ -f "$TK/.claude/parallel/tick.enabled" ] || fail "run did not write tick.enabled"
grep -q 'tick prompt' "$TK/.claude/fake.log" || fail "the tick prompt did not reach the runner"
grep -q 'Read,Edit' "$TK/.claude/fake.log" || fail "the tick allowlist did not reach the runner: $(cat "$TK/.claude/fake.log")"
ok

CASE="tick run: a failure in the script's own steps adds one HUMAN.md item and frees the lock; a failed model tick adds none"
TK="$(tick_repo tick3)"
run_tick "$TK" run TICK_FAIL_STEP=probe
expect_rc "$RC" 7 "$OUT"
grep -q 'tick failed: probe exit 7' "$TK/HUMAN.md" || fail "no HUMAN.md item: $(cat "$TK/HUMAN.md" 2>/dev/null)"
[ "$(grep -c 'tick failed: probe exit 7' "$TK/HUMAN.md")" = 1 ] || fail "more than one item"
[ ! -e "$TK/.claude/parallel/tick.lock.d" ] || fail "the failed run left its lock"
grep -q ' tick failed: probe exit 7' "$TK/.claude/parallel/tick.log" || fail "the failure was not logged"
TK="$(tick_repo tick3b)"
run_tick "$TK" run RUNNER_CLAUDE_BIN=/bin/false
expect_rc "$RC" 0 "$OUT"
grep -q ' tick ran .*exit=[1-9]' "$TK/.claude/parallel/tick.log" || fail "a failed model tick should log its exit: $(cat "$TK/.claude/parallel/tick.log")"
[ ! -e "$TK/HUMAN.md" ] || fail "a failed model tick added a HUMAN.md item"
ok

CASE="tick run: no tick prompt, or no allowlist, logs not-configured and exits 0 with no HUMAN.md item"
TK="$(loop_repo tick4 "$TICK_CFG")"
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
[ "$(tick_log_count "$TK" not-configured)" = 1 ] || fail "no prompt: $(cat "$TK/.claude/parallel/tick.log")"
TK="$(tick_repo tick4b '{}')"
run_tick "$TK" run
expect_rc "$RC" 0 "$OUT"
grep -q 'not-configured: neither' "$TK/.claude/parallel/tick.log" || fail "no allowlist: $(cat "$TK/.claude/parallel/tick.log")"
[ ! -e "$TK/HUMAN.md" ] && [ "$(tick_runners "$TK")" = 0 ] || fail "a not-configured run did something"
ok

CASE="tick kick: the fifth kick in an hour is skipped at cap 4; a kick during a running tick does not count; cap 0 skips all"
TK="$(tick_repo tick5)"
: > "$TK/.claude/parallel/tick.enabled"
mkdir -p "$TK/.claude/parallel/tick.lock.d"
sleep 30 & holder=$!
printf '%s\n' "$holder" > "$TK/.claude/parallel/tick.lock.d/pid"
run_tick "$TK" kick
expect_rc "$RC" 0 "$OUT"
[ ! -e "$TK/.claude/parallel/tick-kicks" ] || fail "a kick during a running tick was counted"
kill "$holder" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
rm -rf "$TK/.claude/parallel/tick.lock.d"
for n in 1 2 3 4; do
  run_tick "$TK" kick
  expect_rc "$RC" 0 "$OUT"
  sleep 1
done
[ "$(tick_runners "$TK")" = 4 ] || fail "expected 4 tick runners, got $(tick_runners "$TK")"
run_tick "$TK" kick
expect_rc "$RC" 0 "$OUT"
[ "$(tick_runners "$TK")" = 4 ] || fail "the fifth kick ran"
grep -q 'kick skipped: cap 4/h' "$TK/.claude/parallel/tick.log" || fail "no cap line: $(cat "$TK/.claude/parallel/tick.log")"
run_tick "$TK" kick TICK_HOUR=2026010102
[ "$(tick_runners "$TK")" = 5 ] || fail "a new hour should allow a kick"
TK="$(tick_repo tick5b '{"pipeline":{"loop":{"kicks_per_hour":0,"tick_allowed_tools":"Read"}}}')"
: > "$TK/.claude/parallel/tick.enabled"
run_tick "$TK" kick
grep -q 'kick skipped: cap 0/h' "$TK/.claude/parallel/tick.log" || fail "cap 0 should skip: $(cat "$TK/.claude/parallel/tick.log")"
[ "$(tick_runners "$TK")" = 0 ] || fail "cap 0 started a tick"
ok

CASE="tick kick: a repo with no tick.enabled creates no file, a pause does not opt in, and a paused repo is left alone"
TK="$(tick_repo tick6)"
run_tick "$TK" kick
expect_rc "$RC" 0 "$OUT"
[ "$(tick_runners "$TK")" = 0 ] || fail "a kick with no tick.enabled started a tick"
[ -z "$(ls -A "$TK/.claude/parallel")" ] || fail "a kick with no tick.enabled created files: $(ls -A "$TK/.claude/parallel")"
run_tick "$TK" "pause --reason y"
run_tick "$TK" resume
run_tick "$TK" kick
[ "$(tick_runners "$TK")" = 0 ] && [ ! -e "$TK/.claude/parallel/tick.enabled" ] || fail "pause/resume opted the repo into kicks"
: > "$TK/.claude/parallel/tick.enabled"
run_tick "$TK" "pause --reason x"
run_tick "$TK" kick
[ "$(tick_runners "$TK")" = 0 ] || fail "a kick ran while paused"
ok

CASE="runner.sh: a lane runner's exit kicks the tick detached, never without tick.enabled (a pause does not opt in), never for a tick-* runner, and the exit code is unchanged"
TK="$(tick_repo tick7)"
run env -u CLAUDE_PROJECT_DIR PARALLEL_STATE_DIR="$TK/.claude/parallel" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$TK/.claude/fake.log" \
  bash -c "cd '$TK' && bash '$RUNNER' start w1 --prompt hi --allowed-tools Read"
expect_rc "$RC" 0 "$OUT"
sleep 1
[ "$(tick_runners "$TK")" = 0 ] || fail "a repo with no tick.enabled was kicked"
run_tick "$TK" "pause --reason z"
run_tick "$TK" resume
run env -u CLAUDE_PROJECT_DIR PARALLEL_STATE_DIR="$TK/.claude/parallel" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$TK/.claude/fake.log"   bash -c "cd '$TK' && bash '$RUNNER' start w1b --prompt hi --allowed-tools Read"
expect_rc "$RC" 0 "$OUT"
sleep 1
[ "$(tick_runners "$TK")" = 0 ] || fail "a pause opted the repo into kicks"
[ ! -e "$TK/.claude/parallel/tick-kicks" ] || fail "a kick counter was written after a pause"
: > "$TK/.claude/parallel/tick.enabled"
run env -u CLAUDE_PROJECT_DIR PARALLEL_STATE_DIR="$TK/.claude/parallel" RUNNER_CLAUDE_BIN="$FAKELOOP" FAKE_LOG="$TK/.claude/fake.log" \
  bash -c "cd '$TK' && bash '$RUNNER' start w2 --prompt hi --allowed-tools Read"
expect_rc "$RC" 0 "$OUT"
waited=0
until [ -n "$(find "$TK/.claude/parallel/runners" -maxdepth 2 -path '*tick-*' -name verdict.json 2>/dev/null | head -n 1)" ]; do
  waited=$((waited + 1)); [ "$waited" -le 75 ] || fail "the exit kick never ran a tick: $(cat "$TK/.claude/parallel/tick.log")"
  sleep 0.2
done
sleep 1
[ "$(tick_runners "$TK")" = 1 ] || fail "expected exactly one kicked tick, got $(tick_runners "$TK")"
ok

CASE="tick cron-lines: prints the hourly line for this repo and installs or writes nothing"
TK="$(tick_repo tick8)"
run_tick "$TK" cron-lines
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -Eq '^0 \* \* \* \* cd ".+" && bash ".+tick\.sh" run >> \.claude/parallel/tick\.log 2>&1$' || fail "line: $OUT"
[ ! -e "$TK/.claude/parallel/tick.log" ] && [ ! -e "$TK/.claude/parallel/STOP" ] || fail "cron-lines wrote a file"
ok

CASE="tick.sh usage names every subcommand and an unknown one is exit 2"
run bash "$TICK"
expect_rc "$RC" 2 "$OUT"
for word in pause resume status run kick cron-lines; do
  printf '%s' "$OUT" | grep -Eq "tick.sh $word( |\$)" || fail "tick.sh usage has no '$word': $OUT"
done
run bash "$TICK" nonsense
assert_rc "$RC" 2 "$OUT"

# ── merge-queue guardrails ───────────────────────────────────────────────────
export PARALLEL_STATE_DIR="$ROOT_TMP/state-guard"
GATE_COUNT="$ROOT_TMP/gate-count"

CASE="merge-queue: a held target index.lock refuses before any gate output exists (exit 6, refused-target-busy)"
GR="$(new_repo guard1)"
GL="$(mk_lane "$GR" g1)"
lane_commit "$GL" g.txt g
: > "$GR/.git/index.lock"
rm -f "$GATE_COUNT"
run bash -c "cd '$GR' && bash '$MQ' land lane/g1 --test-cmd \"echo x >> '$GATE_COUNT'; sh test.sh\""
expect_rc "$RC" 6 "$OUT"
printf '%s' "$OUT" | grep -q 'index is locked' || fail "no lock message: $OUT"
[ ! -e "$GATE_COUNT" ] || fail "the gate ran despite the lock"
[ ! -d "$PARALLEL_STATE_DIR/merge-queue.logs" ] || [ -z "$(ls "$PARALLEL_STATE_DIR/merge-queue.logs")" ] || fail "a gate log exists"
grep -q '"result": "refused-target-busy"' "$PARALLEL_STATE_DIR/merge-queue.verdict.json" || fail "verdict: $(cat "$PARALLEL_STATE_DIR/merge-queue.verdict.json")"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"refused-target-busy"' || fail "not logged"
grep -q '"result":"refused-target-busy"' "$PARALLEL_STATE_DIR/events.v1.jsonl" || fail "no queue.attempt event"
[ "$(git -C "$GR" rev-parse main)" = "$(git -C "$GR" rev-parse HEAD)" ] && [ ! -e "$GR/g.txt" ] || fail "main moved"
rm -f "$GR/.git/index.lock"
ok

CASE="merge-queue: a lock that appears during the gate and clears is retried at the checkout update; the gate runs once"
GL2="$(mk_lane "$GR" g2)"
lane_commit "$GL2" g2.txt g2
rm -f "$GATE_COUNT"
run env MERGE_QUEUE_LOCK_RETRY_S=2 bash -c "cd '$GR' && bash '$MQ' land lane/g2 --test-cmd \"echo x >> '$GATE_COUNT'; : > '$GR/.git/index.lock'; (sleep 1; rm -f '$GR/.git/index.lock') >/dev/null 2>&1 & sh test.sh\""
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'retrying the checkout update' || fail "no retry line: $OUT"
printf '%s' "$OUT" | grep -q 'LANDED' || fail "not landed: $OUT"
[ "$(wc -l < "$GATE_COUNT" | tr -d ' ')" = 1 ] || fail "the gate ran again"
[ -f "$GR/g2.txt" ] || fail "the folder was not moved forward"
ok

CASE="merge-queue: a gate_timeout_s that is not a whole number is refused (exit 7) and the key defaults to no limit"
TR="$(new_repo guard2)"
TL="$(mk_lane "$TR" t1)"
lane_commit "$TL" t.txt t
mkdir -p "$TR/.claude"
printf '{"pipeline":{"parallel":{"gate_timeout_s":"soon"}}}\n' > "$TR/.claude/project.json"
run bash -c "cd '$TR' && bash '$MQ' land lane/t1 --test-cmd 'sh test.sh' --dry-run"
expect_rc "$RC" 7 "$OUT"
printf '{"pipeline":{"parallel":{}}}\n' > "$TR/.claude/project.json"
run bash -c "cd '$TR' && bash '$MQ' land lane/t1 --test-cmd 'sleep 3; sh test.sh' --dry-run"
expect_rc "$RC" 0 "$OUT"
ok

CASE="merge-queue: a gate past gate_timeout_s is killed with its process group (tests-timeout, exit 4); no child survives"
if command -v setsid >/dev/null 2>&1; then
  printf '{"pipeline":{"parallel":{"gate_timeout_s":2}}}\n' > "$TR/.claude/project.json"
  printf '#!/bin/sh\nsleep 300 &\necho $! > "$CHILD_PID_FILE"\nsleep 300\n' > "$ROOT_TMP/slow-gate.sh"
  rm -f "$ROOT_TMP/child.pid"
  before="$(git -C "$TR" rev-parse main)"
  t0="$(date +%s)"
  run env CHILD_PID_FILE="$ROOT_TMP/child.pid" bash -c "cd '$TR' && bash '$MQ' land lane/t1 --test-cmd \"sh '$ROOT_TMP/slow-gate.sh'\""
  expect_rc "$RC" 4 "$OUT"
  [ "$(( $(date +%s) - t0 ))" -lt 60 ] || fail "the gate was not cut short"
  printf '%s' "$OUT" | grep -q 'TESTS TIMED OUT after 2s' || fail "no timeout line: $OUT"
  grep -q '"result": "tests-timeout"' "$PARALLEL_STATE_DIR/merge-queue.verdict.json" || fail "verdict: $(cat "$PARALLEL_STATE_DIR/merge-queue.verdict.json")"
  tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"tests-timeout"' || fail "not logged"
  grep -q '"result":"tests-timeout"' "$PARALLEL_STATE_DIR/events.v1.jsonl" || fail "no queue.attempt event"
  [ -s "$ROOT_TMP/child.pid" ] || fail "the gate never started its child"
  if kill -0 "$(cat "$ROOT_TMP/child.pid")" 2>/dev/null; then fail "the gate's child survived the timeout"; fi
  [ "$(git -C "$TR" rev-parse main)" = "$before" ] || fail "main moved"
  [ -z "$(bash "$LEASE" list 2>/dev/null)" ] || fail "the queue lease was left behind: $(bash "$LEASE" list)"
  ok
else
  echo "[skip] $CASE: setsid is not installed on this host"
fi

CASE="merge-queue: --reland-on-moved rebases and tests once more when the target moved; without it exit 5; a second move is exit 5"
cat > "$ROOT_TMP/mover.sh" <<'MOVER'
#!/bin/sh
n=$(cat "$MOVER_DIR/n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$MOVER_DIR/n"
if [ "$n" -le "$MOVE_UNTIL" ]; then git -C "$MOVER_REPO" commit -q --allow-empty -m "other $n"; fi
sh test.sh
MOVER
RR="$(new_repo guard3)"
RL="$(mk_lane "$RR" r1)"
lane_commit "$RL" r.txt r
rm -rf "$ROOT_TMP/mv"; mkdir -p "$ROOT_TMP/mv"
mq_move() {  # mq_move <move-until> <extra flags...>: land lane/<current> with the gate that moves main
  local until="$1"; shift
  rm -f "$ROOT_TMP/mv/n"
  run env MOVER_DIR="$ROOT_TMP/mv" MOVER_REPO="$RR" MOVE_UNTIL="$until" bash -c "cd '$RR' && bash '$MQ' land $LANE_ARG --test-cmd \"sh '$ROOT_TMP/mover.sh'\" $*"
}
LANE_ARG=lane/r1
mq_move 1
expect_rc "$RC" 5 "$OUT"
[ "$(cat "$ROOT_TMP/mv/n")" = 1 ] || fail "without the flag the gate must run once"
lines="$(wc -l < "$PARALLEL_STATE_DIR/merge-queue.jsonl" | tr -d ' ')"
mq_move 1 --reland-on-moved
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'testing once more' || fail "no re-land line: $OUT"
printf '%s' "$OUT" | grep -q 'LANDED' || fail "not landed: $OUT"
[ "$(cat "$ROOT_TMP/mv/n")" = 2 ] || fail "want two gate runs, got $(cat "$ROOT_TMP/mv/n")"
[ "$(wc -l < "$PARALLEL_STATE_DIR/merge-queue.jsonl" | tr -d ' ')" -eq "$((lines + 1))" ] || fail "want exactly one verdict line for the re-landed run"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"landed"' || fail "last verdict is not landed"
[ -f "$RR/r.txt" ] || fail "the lane did not land"
RL2="$(mk_lane "$RR" r2)"
lane_commit "$RL2" r2.txt r2
LANE_ARG=lane/r2
lines="$(wc -l < "$PARALLEL_STATE_DIR/merge-queue.jsonl" | tr -d ' ')"
mq_move 99 --reland-on-moved
expect_rc "$RC" 5 "$OUT"
[ "$(cat "$ROOT_TMP/mv/n")" = 2 ] || fail "want exactly two gate runs before giving up, got $(cat "$ROOT_TMP/mv/n")"
[ "$(wc -l < "$PARALLEL_STATE_DIR/merge-queue.jsonl" | tr -d ' ')" -eq "$((lines + 1))" ] || fail "want one verdict line"
tail -1 "$PARALLEL_STATE_DIR/merge-queue.jsonl" | grep -q '"result":"target-moved"' || fail "last verdict is not target-moved"
[ ! -e "$RR/r2.txt" ] || fail "the second lane landed"
[ "$(git -C "$RR" worktree list | wc -l)" -eq 3 ] || fail "a temp worktree was left behind: $(git -C "$RR" worktree list)"
ok

CASE="events: tests-timeout counts as a failed gate in the report, and the usage text names the new flag and verdicts"
TSD="$ROOT_TMP/state-timeout-report"
run "$PYB" "$PLUGIN_ROOT/scripts/events.py" queue "$TSD" "$RR" ts=2026-01-01T00:00:00Z result=tests-timeout -- lane/none
run "$PYB" "$PLUGIN_ROOT/scripts/events.py" queue "$TSD" "$RR" ts=2026-01-01T00:00:01Z result=refused-target-busy -- lane/none
grep -q '"result":"tests-timeout"' "$TSD/events.v1.jsonl" && grep -q '"result":"refused-target-busy"' "$TSD/events.v1.jsonl" || fail "results rewritten to other: $(cat "$TSD/events.v1.jsonl")"
run env PARALLEL_STATE_DIR="$TSD" bash "$RUNNER" report --json
printf '%s' "$OUT" | "$PYB" -c '
import json, sys
t = json.load(sys.stdin)["totals"]
assert t["queue_attempts"] == 2 and t["tests_failed"] == 1, t
' || fail "report: $OUT"
run bash "$MQ"
printf '%s' "$OUT" | grep -q -- '--reland-on-moved' || fail "usage lacks --reland-on-moved: $OUT"
grep -q -- '--reland-on-moved' "$PLUGIN_ROOT/skills/orchestrate-parallel-agents/references/tick-prompt.md" || fail "the tick prompt does not pass --reland-on-moved"
run bash "$LANES"
printf '%s' "$OUT" | grep -q 'lanes.sh sweep-locks' || fail "lanes usage lacks sweep-locks"
ok

# ── lanes.sh sweep-locks ──────────────────────────────────────────────────────
CASE="lanes sweep-locks: an empty stale lock goes while git runs in a different worktree; a worktree with a git cwd, a non-empty lock and a fresh lock stay"
if have_proc_cwd; then
  SW="$(new_repo sweep1)"
  LA="$(mk_lane "$SW" sw-a)"; LB="$(mk_lane "$SW" sw-b)"
  mkdir -p "$ROOT_TMP/gitbin"; cp "$(command -v sleep)" "$ROOT_TMP/gitbin/git"
  (cd "$LA" && exec "$ROOT_TMP/gitbin/git" 120) >/dev/null 2>&1 &
  GP=$!
  for _ in $(seq 1 50); do [ "$(cat "/proc/$GP/comm" 2>/dev/null)" = git ] && break; sleep 0.1; done
  if [ "$(cat "/proc/$GP/comm" 2>/dev/null)" != git ]; then
    kill "$GP" 2>/dev/null || true
    echo "[skip] $CASE: this host's sleep cannot be renamed to look like a git process"
  else
    GDA="$(git -C "$LA" rev-parse --git-dir)"; GDB="$(git -C "$LB" rev-parse --git-dir)"; GDM="$SW/.git"
    : > "$GDA/index.lock"; old_touch "$GDA/index.lock"
    : > "$GDB/index.lock"; old_touch "$GDB/index.lock"
    run bash -c "cd '$SW' && bash '$LANES' sweep-locks --dry-run"
    expect_rc "$RC" 0 "$OUT"
    [ -e "$GDA/index.lock" ] && [ -e "$GDB/index.lock" ] || fail "--dry-run removed a lock: $OUT"
    printf '%s' "$OUT" | grep -q 'would remove stale .*sw-b/index.lock' || fail "dry-run did not name the lock: $OUT"
    run bash -c "cd '$SW' && bash '$LANES' sweep-locks"
    expect_rc "$RC" 0 "$OUT"
    [ ! -e "$GDB/index.lock" ] || fail "the empty stale lock was not removed while git ran elsewhere: $OUT"
    printf '%s' "$OUT" | grep -q 'removed stale .*sw-b/index.lock' || fail "the removal was not logged: $OUT"
    [ -e "$GDA/index.lock" ] || fail "a lock in a worktree with a running git was removed: $OUT"
    printf '%s' "$OUT" | grep -q 'kept .*sw-a/index.lock' || fail "no kept line: $OUT"
    printf 'pid 1\n' > "$GDM/index.lock"; old_touch "$GDM/index.lock"
    : > "$GDB/index.lock"
    run bash -c "cd '$SW' && bash '$LANES' sweep-locks"
    [ -e "$GDM/index.lock" ] || fail "a non-empty lock was removed"
    printf '%s' "$OUT" | grep -q 'not empty and more than 10 minutes old' || fail "no warning for the non-empty lock: $OUT"
    [ -e "$GDB/index.lock" ] || fail "a fresh lock was removed"
    kill "$GP" 2>/dev/null || true; wait "$GP" 2>/dev/null || true
    rm -f "$GDM/index.lock"
    run bash -c "cd '$SW' && bash '$LANES' sweep-locks"
    [ ! -e "$GDA/index.lock" ] || fail "the lock stayed after its git process ended: $OUT"
    ok
  fi
else
  echo "[skip] $CASE: no readable /proc/<pid>/cwd on this host (the older 10-minute rule is covered by the loop-runner case)"
fi

CASE="loop-runner --lane: pipeline.loop.lock_reaper false leaves a stale lock alone"
LR="$(loop_repo lockoff1 '{"pipeline":{"loop":{"lock_reaper":false},"parallel":{"gate_command":"sh test.sh","runner":{"allowed_tools":"Read,Edit"}}}}' '- [ ] (P1) Some row')"
: > "$LR/.git/index.lock"; old_touch "$LR/.git/index.lock"
run_loop "$LR"
expect_rc "$RC" 0 "$OUT"
[ -e "$LR/.git/index.lock" ] || fail "the lock was removed with lock_reaper false: $OUT"
printf '%s' "$OUT" | grep -q 'removed stale\|would remove\|left in place' && fail "the sweep still looked at locks: $OUT"
ok

CASE="tick run: a stale empty index.lock is swept before the model tick and logged; lock_reaper false leaves it"
if have_proc_cwd || command -v pgrep >/dev/null 2>&1; then
  TK="$(tick_repo tick9)"
  : > "$TK/.git/index.lock"; old_touch "$TK/.git/index.lock"
  run_tick "$TK" run
  expect_rc "$RC" 0 "$OUT"
  [ ! -e "$TK/.git/index.lock" ] || fail "the stale lock stayed: $(cat "$TK/.claude/parallel/tick.log")"
  grep -q 'tick locks: removed stale .*index.lock' "$TK/.claude/parallel/tick.log" || fail "removal not logged: $(cat "$TK/.claude/parallel/tick.log")"
  [ "$(tick_runners "$TK")" = 1 ] || fail "the tick did not run after the sweep"
  TK="$(tick_repo tick10 '{"pipeline":{"loop":{"tick_allowed_tools":"Read,Edit","lock_reaper":false},"parallel":{"gate_command":"sh test.sh"}}}')"
  : > "$TK/.git/index.lock"; old_touch "$TK/.git/index.lock"
  run_tick "$TK" run
  expect_rc "$RC" 0 "$OUT"
  [ -e "$TK/.git/index.lock" ] || fail "the lock was removed with lock_reaper false"
  ok
else
  echo "[skip] $CASE: neither /proc/<pid>/cwd nor pgrep on this host"
fi

# ── tick.sh pick --dry-run, queue-columns and the shadow log ────────────────
HUMAN="$PLUGIN_ROOT/scripts/human-questions.sh"
PICK_HEAD='| lane | row | state | starts when | reviewer | notes | p | starts | serial | needs |'
PICK_SEP='|---|---|---|---|---|---|---|---|---|---|'
# pick_repo <name> [max_writers]: a tick repo with an empty queue table that has the picker's columns.
pick_repo() {
  local d; d="$(tick_repo "$1" "{\"pipeline\":{\"loop\":{\"tick_allowed_tools\":\"Read,Edit\"},\"parallel\":{\"gate_command\":\"sh test.sh\",\"max_writers\":${2:-9}}}}")"
  mkdir -p "$d/.claude/parallel/briefs"
  printf '%s\n%s\n' "$PICK_HEAD" "$PICK_SEP" > "$d/.claude/parallel/queue.md"
  printf '%s' "$d"
}
# qrow <repo> <lane> <state> <p> <starts> [serial] [needs]
qrow() { printf '| %s | row-%s | %s | free text | sonnet | | %s | %s | %s | %s |\n' "$2" "$2" "$3" "$4" "$5" "${6:-}" "${7:-}" >> "$1/.claude/parallel/queue.md"; }
# brief <repo> <lane> <glob>...: a brief whose `## You own` list is those globs.
brief() {
  local r="$1" l="$2"; shift 2
  { printf '# Brief: @%s\n\n## Goal\nx\n\n## You own (the only paths you may change)\n' "$l"; for g in "$@"; do printf -- '- %s\n' "$g"; done; printf '\n## You must not touch\n- src/other/**\n'; } > "$r/.claude/parallel/briefs/$l.md"
}
# pick_json <repo> [ENV=VALUE...]: the dry-run answer, with RC and OUT set.
pick_json() { local r="$1"; shift; run_tick "$r" "pick --dry-run --json" "$@"; }
picked() { printf '%s' "$OUT" | grep -q "\"started\": \[$1\]" || fail "started is not [$1]: $OUT"; }
skipped_as() { printf '%s' "$OUT" | grep -q "{\"lane\": \"$1\", \"reason\": \"$2\"}" || fail "$1 was not skipped as $2: $OUT"; }

CASE="tick pick: each starts form, attended, priority order and file order"
PK="$(pick_repo pick1)"
qrow "$PK" a QUEUED 5 now;                              brief "$PK" a 'src/a/**'
qrow "$PK" b QUEUED 1 after:zed;                        brief "$PK" b 'src/b/**'
qrow "$PK" c QUEUED 2 after:d,e;                        brief "$PK" c 'src/c/**'
qrow "$PK" d DONE\ abc123 1 now
qrow "$PK" e DONE\ def456 1 now
qrow "$PK" f QUEUED 3 'not-before:2099-01-01T00:00Z';   brief "$PK" f 'src/f/**'
qrow "$PK" g QUEUED 3 'not-before:2000-01-01T00:00Z';   brief "$PK" g 'src/g/**'
qrow "$PK" h QUEUED 2 attended;                         brief "$PK" h 'src/h/**'
qrow "$PK" i QUEUED 2 NOW;                              brief "$PK" i 'src/i/**'
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked '"c", "i", "g", "a"'
skipped_as b 'waiting:after:zed'
skipped_as f 'waiting:not-before:2099-01-01T00:00Z'
skipped_as h 'waiting:attended'
run_tick "$PK" "pick --dry-run"
expect_rc "$RC" 0 "$OUT"
printf '%s\n' "$OUT" | grep -q '^would start: c, i, g, a$' || fail "text form: $OUT"
printf '%s\n' "$OUT" | grep -q '^skip h: waiting:attended$' || fail "text form lacks the skip: $OUT"
cmp -s "$PK/.claude/parallel/queue.md" "$PK/.claude/parallel/queue.md" && [ ! -e "$PK/.claude/parallel/runners" ] || fail "the dry run started or wrote something"
ok

CASE="tick pick: a needs id blocks only while it is open in HUMAN.md"
PK="$(pick_repo pick2)"
run bash "$HUMAN" add --question "which way?" --file "$PK/HUMAN.md"
expect_rc "$RC" 0 "$OUT"
qrow "$PK" a QUEUED 1 now '' Q1;       brief "$PK" a 'src/a/**'
qrow "$PK" b QUEUED 2 now '' Q1,Q99;   brief "$PK" b 'src/b/**'
qrow "$PK" c QUEUED 3 now '' Q99;      brief "$PK" c 'src/c/**'
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked '"c"'
skipped_as a 'needs:Q1'
skipped_as b 'needs:Q1'
run bash "$HUMAN" close --id Q1 --reason "answered elsewhere" --source test --file "$PK/HUMAN.md"
expect_rc "$RC" 0 "$OUT"
pick_json "$PK"
picked '"a", "b", "c"'
ok

CASE="tick pick: an owned-path overlap skips against a live lane and against a lane this pass starts; a missing brief and an empty list are named"
PK="$(pick_repo pick3)"
qrow "$PK" live1 RUNNING 1 now;          brief "$PK" live1 'src/live/**'
qrow "$PK" a QUEUED 1 now;               brief "$PK" a 'src/live/x.py'
qrow "$PK" b QUEUED 2 now;               brief "$PK" b 'docs/**' '`web/*.ts` and more'
qrow "$PK" c QUEUED 3 now;               brief "$PK" c 'web/app.ts'
qrow "$PK" d QUEUED 4 now
qrow "$PK" e QUEUED 5 now;               printf '# Brief: @e\n\n## Goal\nx\n' > "$PK/.claude/parallel/briefs/e.md"
qrow "$PK" f QUEUED 6 now;               brief "$PK" f 'src/clean/**'
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked '"b", "f"'
skipped_as a 'overlap:live1'
skipped_as c 'overlap:b'
skipped_as d 'no-brief'
skipped_as e 'no-owned-paths'
printf '%s' "$OUT" | grep -q '"live": \["live1"\]' || fail "live lanes: $OUT"
ok

CASE="tick pick: the writer cap counts live queue rows and a lane with no queue row; the default cap is 2"
PK="$(pick_repo pick4 2)"
qrow "$PK" r1 'IN REVIEW' 1 now
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
qrow "$PK" b QUEUED 2 now; brief "$PK" b 'src/b/**'
pick_json "$PK"
picked '"a"'
skipped_as b cap
PK="$(pick_repo pick4b 3)"
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
run bash -c "cd '$PK' && bash '$LANES' create stray --no-task-row"
expect_rc "$RC" 0 "$OUT"
pick_json "$PK"
printf '%s' "$OUT" | grep -q '"live": \["stray"\]' || fail "a lane with no queue row is live: $OUT"
picked '"a"'
rm -f "$PK/.claude/project.json"
qrow "$PK" b QUEUED 2 now; brief "$PK" b 'src/b/**'
qrow "$PK" c QUEUED 3 now; brief "$PK" c 'src/c/**'
pick_json "$PK"
picked '"a"'
skipped_as b cap
skipped_as c cap
ok

CASE="tick pick: one live lane per serial class, live or about to start"
PK="$(pick_repo pick5)"
qrow "$PK" a QUEUED 1 now db;  brief "$PK" a 'db/a/**'
qrow "$PK" b QUEUED 2 now db;  brief "$PK" b 'db/b/**'
qrow "$PK" c QUEUED 3 now;     brief "$PK" c 'db/c/**'
qrow "$PK" d QUEUED 4 now ui;  brief "$PK" d 'ui/d/**'
pick_json "$PK"
picked '"a", "c", "d"'
skipped_as b 'serial:db'
PK="$(pick_repo pick5b)"
qrow "$PK" run1 RUNNING 1 now db
qrow "$PK" a QUEUED 1 now db;  brief "$PK" a 'db/a/**'
pick_json "$PK"
picked ''
skipped_as a 'serial:db'
ok

CASE="tick pick: an unparsed cell, a row naming two lanes and a bad needs cell are skipped as unparsed with exit 0"
PK="$(pick_repo pick6)"
qrow "$PK" a QUEUED 1 'whenever';      brief "$PK" a 'src/a/**'
qrow "$PK" 'b, c' QUEUED 1 now;        brief "$PK" b 'src/b/**'
qrow "$PK" d QUEUED 1 now '' 'Q1 Q2';  brief "$PK" d 'src/d/**'
qrow "$PK" e QUEUED x now;             brief "$PK" e 'src/e/**'
qrow "$PK" ok QUEUED 1 now;            brief "$PK" ok 'src/ok/**'
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked '"ok"'
skipped_as a unparsed
skipped_as 'b, c' unparsed
skipped_as d unparsed
skipped_as e unparsed
ok

CASE="tick pick: a queue table without the new columns reports every QUEUED row unparsed and exits 0; a missing queue file is empty"
PK="$(tick_repo pick7)"
mkdir -p "$PK/.claude/parallel/briefs"
printf '| lane | row | state | starts when | reviewer | notes |\n|---|---|---|---|---|---|\n| a | r | QUEUED | now | s | |\n| b | r | RUNNING | now | s | |\n' > "$PK/.claude/parallel/queue.md"
brief "$PK" a 'src/a/**'
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked ''
skipped_as a unparsed
rm -f "$PK/.claude/parallel/queue.md"
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked ''
ok

CASE="tick pick: without --dry-run it refuses with exit 2 and changes nothing"
PK="$(pick_repo pick8)"
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
before="$(cat "$PK/.claude/parallel/queue.md")"
run_tick "$PK" pick
expect_rc "$RC" 2 "$OUT"
printf '%s' "$OUT" | grep -q 'only --dry-run' || fail "no refusal message: $OUT"
[ "$(cat "$PK/.claude/parallel/queue.md")" = "$before" ] || fail "the queue changed"
[ ! -e "$PK/.claude/parallel/runners" ] || fail "a runner started"
ok

CASE="tick pick: a queue.md with Windows line endings reads the same"
PK="$(pick_repo pick9)"
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
qrow "$PK" b QUEUED 2 'after:a'; brief "$PK" b 'src/b/**'
sed -i 's/$/\r/' "$PK/.claude/parallel/queue.md"
sed -i 's/$/\r/' "$PK/.claude/parallel/briefs/a.md"
pick_json "$PK"
expect_rc "$RC" 0 "$OUT"
picked '"a"'
skipped_as b 'waiting:after:a'
ok

CASE="tick queue-columns: adds the four columns after the last one, keeps the rows and CRLF endings, and a second run changes nothing"
PK="$(tick_repo qc1)"
mkdir -p "$PK/.claude/parallel"
printf '# queue\n\n| lane | row | state | starts when | reviewer | notes |\r\n|------|-----|-------|-------------|----------|-------|\r\n| a | r | QUEUED | after a | s | note |\r\n| b | r | DONE abc | | s | |\r\n\ntrailing text\n' > "$PK/.claude/parallel/queue.md"
run_tick "$PK" queue-columns
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q 'added: p,starts,serial,needs' || fail "output: $OUT"
head -n 3 "$PK/.claude/parallel/queue.md" | tail -n 1 | tr -d '\r' | grep -q '^| lane | row | state | starts when | reviewer | notes | p | starts | serial | needs |$' || fail "header: $(cat "$PK/.claude/parallel/queue.md")"
grep -q '^| a | r | QUEUED | after a | s | note |  |  |  |  |'"$(printf '\r')"'$' "$PK/.claude/parallel/queue.md" || fail "row a: $(cat -A "$PK/.claude/parallel/queue.md")"
grep -q '^trailing text$' "$PK/.claude/parallel/queue.md" || fail "text after the table was lost"
cp "$PK/.claude/parallel/queue.md" "$PK/.claude/parallel/queue.before"
run_tick "$PK" queue-columns
expect_rc "$RC" 0 "$OUT"
printf '%s' "$OUT" | grep -q unchanged || fail "second run: $OUT"
cmp -s "$PK/.claude/parallel/queue.md" "$PK/.claude/parallel/queue.before" || fail "a second run changed the file"
rm -f "$PK/.claude/parallel/queue.before"
run_tick "$(tick_repo qc2)" queue-columns
expect_rc "$RC" 1 "$OUT"
ok

CASE="tick run: one shadow-log line per run records what the picker would start against what the model moved; a failing picker is logged and the tick still runs"
PK="$(pick_repo shadow1)"
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
qrow "$PK" b QUEUED 2 attended; brief "$PK" b 'src/b/**'
run_tick "$PK" run
expect_rc "$RC" 0 "$OUT"
[ "$(wc -l < "$PK/.claude/parallel/pick-shadow.log" | tr -d ' ')" = 1 ] || fail "want one shadow line: $(cat "$PK/.claude/parallel/pick-shadow.log" 2>&1)"
grep -q '^[0-9TZ:-]* would-start=a moved=- agree=no$' "$PK/.claude/parallel/pick-shadow.log" || fail "line: $(cat "$PK/.claude/parallel/pick-shadow.log")"
[ "$(tick_runners "$PK")" = 1 ] || fail "the tick did not run"
sed -i 's/| QUEUED | free text | sonnet | | 1 | now/| RUNNING | free text | sonnet | | 1 | now/' "$PK/.claude/parallel/queue.md"
run_tick "$PK" run TICK_HOUR=2026010102
expect_rc "$RC" 0 "$OUT"
[ "$(wc -l < "$PK/.claude/parallel/pick-shadow.log" | tr -d ' ')" = 2 ] || fail "want two shadow lines"
tail -n 1 "$PK/.claude/parallel/pick-shadow.log" | grep -q 'would-start=- moved=- agree=yes$' || fail "second line: $(cat "$PK/.claude/parallel/pick-shadow.log")"
PK="$(pick_repo shadow2)"
qrow "$PK" a QUEUED 1 now; brief "$PK" a 'src/a/**'
printf '| lane | state |\n| \377\376 | QUEUED |\n' >> "$PK/.claude/parallel/queue.md"
run_tick "$PK" run
expect_rc "$RC" 0 "$OUT"
grep -q ' tick pick failed rc=' "$PK/.claude/parallel/tick.log" || fail "the picker failure was not logged: $(cat "$PK/.claude/parallel/tick.log")"
grep -q 'pick-error=rc[0-9]* *$' "$PK/.claude/parallel/pick-shadow.log" || fail "shadow line: $(cat "$PK/.claude/parallel/pick-shadow.log")"
[ "$(tick_runners "$PK")" = 1 ] || fail "a failing picker stopped the tick"
ok

echo
echo "test-parallel.sh: all cases ok"
