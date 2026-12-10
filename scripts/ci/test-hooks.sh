#!/usr/bin/env bash
# test-hooks.sh — regression harness for the deterministic controls that make
# policy DETERMINISTIC instead of prose-enforced: scripts/hooks/enforce-model-cap.sh,
# scripts/hooks/stop-gate.sh (envelope/test states, its timeout-runner
# resolution -- timeout/gtimeout/perl fallback -- and its fail-closed git
# trust check: tracked, no-git-on-PATH, and not-a-git-repo all stand down),
# scripts/protect-tests.sh (a CLI,
# not a wired hook -- it earns a place here on scope alone; see its own header
# for why it is not under scripts/hooks/), scripts/hooks/next-action.sh
# (interpreter probe + the .next-action seam's dedup/staleness/depth-warning
# contract), scripts/hooks/run-cost-report.sh (recency-based envelope selection,
# the this-session bound on which envelope may be reported, and its three-tier
# interpreter resolution), scripts/hooks/reseed-context.sh (three-tier
# interpreter resolution -- this script's FIRST CI coverage), and
# scripts/close-tasks.sh (trailer-only `_manual_`/`_followup_` matching, the
# phase-aware `reconcile` refinement, `board`'s `manual` field, and `rows`'
# first-run row lookup), scripts/record-decision.sh harvest/prune, scripts/gotcha-prune.sh, scripts/hooks/memory-prune.sh, scripts/hooks/stage-template.sh (opt-in template-body
# injection on a stage change, its once-per-stage memory and size cut), and -- through scripts/ci/test-parallel.sh, called at
# the end -- scripts/lease.sh, lanes.sh, merge-queue.sh and runner.sh.
#
# Builds fresh scratch project dirs under /tmp, feeds each hook sample stdin JSON
# against a `.claude/project.json`, and asserts on stdout with `grep -q`. Mirrors
# scripts/ci/setup-roundtrip.sh's shape (set -euo pipefail, trap cleanup, /tmp
# scratch — never a Windows TEMP path, setup.sh and these hooks choke on
# backslashes). Exits 1 on the FIRST failing case, printing which one and why;
# every case prints "[ok] <name>" as it passes.
#
# Usage: bash scripts/ci/test-hooks.sh

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
CAP_HOOK="$PLUGIN_ROOT/scripts/hooks/enforce-model-cap.sh"
GATE_HOOK="$PLUGIN_ROOT/scripts/hooks/stop-gate.sh"
PROTECT_TESTS="$PLUGIN_ROOT/scripts/protect-tests.sh"
NEXT_ACTION_HOOK="$PLUGIN_ROOT/scripts/hooks/next-action.sh"
COST_HOOK="$PLUGIN_ROOT/scripts/hooks/run-cost-report.sh"
RESEED_HOOK="$PLUGIN_ROOT/scripts/hooks/reseed-context.sh"
OVERSEER_HOOK="$PLUGIN_ROOT/scripts/hooks/overseer-handoff.sh"
PYRESOLVE_HOOK="$PLUGIN_ROOT/scripts/hooks/_pyresolve.sh"
CLOSE_TASKS="$PLUGIN_ROOT/scripts/close-tasks.sh"
ROOT_TMP="/tmp/test-hooks-$$"

cleanup() { rm -rf "$ROOT_TMP" || true; }
trap cleanup EXIT
rm -rf "$ROOT_TMP"
mkdir -p "$ROOT_TMP"

CASE=""
fail() {
  echo "[FAIL] $CASE: $1" >&2
  exit 1
}
ok() { echo "[ok] $CASE"; }

assert_empty() {
  [ -z "$1" ] || fail "expected NO output, got: $1"
  ok
}
assert_match() {
  printf '%s' "$1" | grep -q -- "$2" || fail "expected output to contain '$2', got: $1"
  ok
}
assert_no_match() {
  if printf '%s' "$1" | grep -q -- "$2"; then fail "expected output to NOT contain '$2', got: $1"; fi
  ok
}
assert_rc() {
  [ "$1" -eq "$2" ] || fail "expected exit $2, got $1"
  ok
}

# Blinds `command -v <name>` for a fixed set of names to whatever runs "$@",
# WITHOUT touching the real jq/python3/etc. on this host's PATH -- used to
# prove a hook's fallback resolution (BRAINSTORM_PYTHON or a
# .claude/project.json `python` key) actually engages instead of a real match
# on this machine masking a broken probe. Defining `command` as a shell
# function only takes effect for the DURATION of "$@" (it delegates to the
# real builtin via `builtin command` for every other name), and every call
# site below invokes this inside a `$(...)` command substitution, which bash
# always runs in a subshell -- so the shadow function never escapes to affect
# any later test in this file, with no explicit unset required.
#
# NOTE: this only fools code that EXPLICITLY calls `command -v NAME` before
# acting. stop-gate.sh's PRE-FIX timeout/gtimeout resolution has no such
# check -- it invokes `timeout ...` directly -- so blinding `command -v
# timeout` here does nothing to it (the real /usr/bin/timeout is still
# reachable via ordinary PATH lookup); confirmed by hand while writing the
# step-10 tests below. Proving THAT bug needs build_restricted_path instead.
hide_from_command_v() {
  local hidden="$1"; shift
  # shellcheck disable=SC2317  # invoked indirectly via `command -v` lookups below
  command() {
    local _h
    if [ "${1:-}" = "-v" ]; then
      for _h in $HIDE_FROM_COMMAND_V; do
        [ "${2:-}" = "$_h" ] && return 1
      done
    fi
    builtin command "$@"
  }
  export -f command
  HIDE_FROM_COMMAND_V="$hidden" "$@"
}

# Builds a scratch bin dir wired up as a real, restricted PATH: a tiny wrapper
# script per essential tool (bash/sh/perl/jq/python*/coreutils basics),
# resolved from THIS host's actual PATH, EXCLUDING every name in $1. Unlike
# hide_from_command_v, this changes what a bare `foo ...` invocation actually
# finds -- required to prove stop-gate.sh's PRE-FIX behavior (which shells
# out to `timeout` with no existence check) and its POST-FIX ladder both.
#
# Each entry is a wrapper SCRIPT that `exec`s the real tool's resolved
# absolute path, not a symlink -- a symlinked native .exe (perl.exe on this
# Windows/MSYS host) fails to load its shared libraries when run from outside
# its real install directory ("error while loading shared libraries"), since
# the OS's DLL search follows the invoked path's directory. A wrapper script
# instead execs the ORIGINAL absolute path, so the OS loads the real .exe
# from its real directory and DLL resolution is unaffected.
build_restricted_path() {
  local exclude="$1" bindir="$2"
  rm -rf "$bindir"; mkdir -p "$bindir"
  local essential="bash sh perl jq python3 python py git cat grep sed tail wc rm mkdir mv cp chmod dirname basename tr head ls"
  local name resolved skip ex
  for name in $essential; do
    resolved="$(command -v "$name" 2>/dev/null || true)"
    [ -n "$resolved" ] || continue
    skip=0
    for ex in $exclude; do [ "$name" = "$ex" ] && skip=1; done
    [ "$skip" -eq 1 ] && continue
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$resolved" > "$bindir/$name"
    chmod +x "$bindir/$name"
  done
}
BASH_ABS="$(command -v bash)"

# A proven-RUNNING python, resolved once up front via scripts/py.sh's own
# resolution order (not a bare `command -v python3`, which on this host
# resolves to a broken Microsoft Store stub -- `command -v` succeeds, running
# it does not). Used to build fakebin fixtures below that need a real working
# interpreter under a different name (e.g. a `py` launcher fixture).
REAL_PY_NAME="$(bash "$PLUGIN_ROOT/scripts/py.sh" --print 2>/dev/null | tr -d '\r')"
REAL_PY_ABS="$(command -v "$REAL_PY_NAME" 2>/dev/null || true)"

# ── enforce-model-cap.sh: the eleven-payload matrix ─────────────────────────
# Each case gets its own scratch project dir so state never leaks between cases.

cap_dir() { local d="$ROOT_TMP/cap-$1"; mkdir -p "$d/.claude/agents"; printf '%s' "$d"; }

run_cap() {
  local proj="$1" input="$2"
  CLAUDE_PROJECT_DIR="$proj" bash "$CAP_HOOK" <<<"$input"
}

CASE="cap: not enforced"
d="$(cap_dir 01)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": false}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_empty "$out"

CASE="cap: opus -> sonnet"
d="$(cap_dir 02)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: review: exempt"
d="$(cap_dir 03)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"review: correctness lens"}}')"
assert_empty "$out"

CASE="cap: haiku untouched"
d="$(cap_dir 04)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"haiku","description":"do stuff"}}')"
assert_empty "$out"

CASE="cap: pinned agent untouched"
d="$(cap_dir 05)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
cat > "$d/.claude/agents/pinned-agent.md" <<'EOF'
---
name: pinned-agent
description: synthetic pinned agent for test-hooks.sh
model: haiku
---
Body.
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"subagent_type":"pinned-agent","description":"do stuff"}}')"
assert_empty "$out"

CASE="cap: pin above cap clamped"
d="$(cap_dir 05b)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "haiku"}}
EOF
cat > "$d/.claude/agents/sonnet-agent.md" <<'EOF'
---
name: sonnet-agent
description: synthetic sonnet-pinned agent for test-hooks.sh
model: sonnet
---
Body.
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"subagent_type":"sonnet-agent","description":"do stuff"}}')"
assert_match "$out" '"model": "haiku"'

CASE="cap: model: inherit is no pin -- the cap is set"
d="$(cap_dir 05c)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
cat > "$d/.claude/agents/inherit-agent.md" <<'EOF'
---
name: inherit-agent
description: synthetic inherit-pinned agent for test-hooks.sh
model: inherit
---
Body.
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"subagent_type":"inherit-agent","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: unpinned agent filled"
d="$(cap_dir 06)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
cat > "$d/.claude/agents/unpinned-agent.md" <<'EOF'
---
name: unpinned-agent
description: synthetic unpinned agent for test-hooks.sh
---
Body.
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"subagent_type":"unpinned-agent","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: general-purpose filled"
d="$(cap_dir 07)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"subagent_type":"general-purpose","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: fable clamped"
d="$(cap_dir 08)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"fable","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: non-Agent tool ignored"
d="$(cap_dir 09)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Bash","tool_input":{"command":"ls"}}')"
assert_empty "$out"

CASE="cap: full model id"
d="$(cap_dir 10)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"claude-opus-4-1-20250805","description":"do stuff"}}')"
assert_match "$out" '"model": "sonnet"'

CASE="cap: malformed config"
d="$(cap_dir 11)"
printf '{ this is not valid json' > "$d/.claude/project.json"
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_empty "$out"

CASE="cap: opus dispatch within an opus cap passes through untouched (the escalated final fix-loop iteration)"
d="$(cap_dir 12)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "opus"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_empty "$out"

CASE="cap: no models.cap (= no ceiling) -> enforce_cap:true is a no-op, an opus dispatch is not rewritten"
d="$(cap_dir 13)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"implement": "opus"}}
EOF
out="$(run_cap "$d" '{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_empty "$out"

# ── cap: interpreter resolution -- finding 1. The probe used to try only
#    python3/python, never `py`, so a machine whose ONLY working interpreter is
#    the `py` launcher had enforce_cap silently do nothing. Blind python3/python
#    from `command -v` (not the real ones on THIS host) and prove `py` alone
#    still resolves the enforcement; then blind all three and prove the hook
#    now WARNS instead of going silent. ───────────────────────────────────────

CASE="cap: py launcher alone (python3/python hidden) still enforces the cap"
d="$(cap_dir 13)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] cap: py launcher fallback -- could not resolve an absolute python path on this host"
else
  fakebin="$ROOT_TMP/cap-fakebin-13"
  mkdir -p "$fakebin"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PY_ABS" > "$fakebin/py"
  chmod +x "$fakebin/py"
  out="$(hide_from_command_v "python3 python" env PATH="$fakebin:$PATH" CLAUDE_PROJECT_DIR="$d" \
        bash "$CAP_HOOK" <<<'{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
  assert_match "$out" '"model": "sonnet"'
fi

CASE="cap: no interpreter at all while enforce_cap:true -> visible systemMessage warning, never silent"
d="$(cap_dir 14)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"enforce_cap": true}, "models": {"cap": "sonnet"}}
EOF
out="$(hide_from_command_v "python3 python py" env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" \
      bash "$CAP_HOOK" <<<'{"tool_name":"Agent","tool_input":{"model":"opus","description":"do stuff"}}')"
assert_match "$out" '"systemMessage"'
assert_match "$out" 'enforce_cap is true but no working Python'

# ── stop-gate.sh: off-by-default, envelope/test states, and the two-blocker
#    contention cases (stop_hook_active, pending sentinel) ──────────────────

gate_dir() {
  local d="$ROOT_TMP/gate-$1"
  mkdir -p "$d/.claude/pipeline/demo"
  # Every other gate_dir-based case below assumes the OLD "no git repo at
  # all" behavior falls through to trusted/runs -- that was the fail-open
  # bug. Post-fix, a non-repo dir stands down instead, so these scratch dirs
  # need to actually BE a (git-init'd, nothing committed) repo to land in the
  # untracked-inside-a-repo/trusted bucket these cases intend to exercise.
  # The explicit fail-closed cases ("not a git repo" / "git hidden from
  # PATH") build their own dirs instead of calling gate_dir, on purpose.
  #
  # The `|| true` on `git init` itself only defers the failure past this
  # line -- it is NOT the guard. If `git init` fails (e.g. a CI runner's
  # safe.directory/ownership restriction), `$d` is NOT a work tree and the
  # fail-closed stop-gate stands down on it for the SAME reason the explicit
  # "not a git repo" case exercises on purpose -- every case below that
  # asserts only the ABSENCE of a block would then pass for the wrong
  # reason (git distrust, not the behavior under test). The real guard is
  # the explicit check right after: assert the work tree actually exists
  # and fail the whole suite loudly, with a clear message, if it doesn't --
  # letting `git init`'s own failure hit `set -e` directly here would abort
  # the same way but silently, with no explanation.
  (cd "$d" && git init -q) >/dev/null 2>&1 || true
  if ! git -C "$d" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "[FAIL] gate_dir $1: 'git init' at $d did not produce a usable git" \
         "work tree (safe.directory/ownership restriction on this host?)." \
         "Every gate_dir case assumes a real, trusted work tree -- without" \
         "one, the fail-closed stop-gate stands down for the wrong reason" \
         "and absence-of-block assertions would pass vacuously." >&2
    exit 1
  fi
  printf '%s' "$d"
}

gate_envelope_in_progress() {
  cat > "$1/.claude/pipeline/demo/run.json" <<'EOF'
{"status": "in_progress"}
EOF
}

run_gate() {
  local proj="$1" input="$2"
  CLAUDE_PROJECT_DIR="$proj" bash "$GATE_HOOK" <<<"$input"
}

CASE="gate: off by default -> silent (no output for any input)"
d="$(gate_dir 01)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"test": {"unit": "exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_empty "$out"
out="$(run_gate "$d" '{"stop_hook_active": true}')"
assert_empty "$out"
echo '{"cmd":"/gotcha x","source":"test","confirm":false}' > "$d/.claude/.next-action"
out="$(run_gate "$d" '{}')"
assert_empty "$out"
rm -f "$d/.claude/.next-action"

CASE="gate: no envelope -> silent"
d="$(gate_dir 02)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_empty "$out"

CASE="gate: envelope in_progress + green tests -> silent AFTER the first-run announcement"
d="$(gate_dir 03)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "exit 0"}}
EOF
# The very first Stop of a run still names the exact command once (finding 4:
# transparency before ever auto-running a shell command on your behalf) --
# only the SECOND Stop on the same run is the old silent-on-green case.
out="$(run_gate "$d" '{}')"
assert_match "$out" '"systemMessage"'
assert_match "$out" 'exit 0'
out="$(run_gate "$d" '{}')"
assert_empty "$out"

CASE="gate: red tests -> decision:block"
d="$(gate_dir 04)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo boom && exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_match "$out" '"decision": "block"'
out="$(run_gate "$d" '{}')"
assert_match "$out" 'stop-gate: tests red'

CASE="gate: hop budget exhausted -> silent with systemMessage"
d="$(gate_dir 05)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests", "loop": {"max_hops": 2}}, "test": {"unit": "exit 1"}}
EOF
run_gate "$d" '{}' >/dev/null
run_gate "$d" '{}' >/dev/null
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'

CASE="gate: missing command -> silent (never blocks)"
d="$(gate_dir 06)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "this-command-does-not-exist-xyz"}}
EOF
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'

CASE="gate: stop_hook_active true -> silent even with red tests"
d="$(gate_dir 07)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "exit 1"}}
EOF
out="$(run_gate "$d" '{"stop_hook_active": true}')"
assert_empty "$out"

CASE="gate: pending .next-action sentinel -> silent (non-blocking) even with red tests"
d="$(gate_dir 08)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "exit 1"}}
EOF
echo '{"cmd":"/gotcha x","source":"test","confirm":false}' > "$d/.claude/.next-action"
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'
[ -f "$d/.claude/.next-action" ] || fail "stop-gate.sh must PEEK the sentinel, never consume it"

CASE="gate: red tests with no output -> reason has real content after the em-dash"
d="$(gate_dir 09)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_match "$out" '"decision": "block"'
out="$(run_gate "$d" '{}')"
assert_match "$out" 'tests red'
assert_match "$out" 'command produced no output; exit code 1'

CASE="gate: auto_continue true -> silent, no decision key, even with red tests"
d="$(gate_dir 10)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests", "loop": {"auto_continue": true}}, "test": {"unit": "echo boom && exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'

CASE="gate: legacy FLAT pipeline.auto_continue alias also stands down (mutual exclusion holds either spelling)"
d="$(gate_dir 11)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests", "auto_continue": true}, "test": {"unit": "echo boom && exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'

CASE="gate: hop budget resets on standdown -- the NEXT Stop runs tests again instead of standing down forever"
d="$(gate_dir 12)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests", "loop": {"max_hops": 2}}, "test": {"unit": "exit 1"}}
EOF
printf '2' > "$d/.claude/.stop-gate-hops"
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" 'hop budget'
out="$(run_gate "$d" '{}')"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'stop-gate: tests red'

CASE="gate: timeout AND gtimeout both unresolvable -- falls back to perl and still runs+blocks (stock-macOS shape)"
d="$(gate_dir 13)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo boom && exit 1"}}
EOF
# A REAL restricted PATH (see build_restricted_path) -- this is the exact
# stock-macOS shape: no coreutils `timeout(1)` at all, but perl ships by
# default. Before the fix, this hook shelled out to `timeout` unconditionally
# with no existence check; bash's own "timeout: command not found" is exit
# 127, which this hook mapped to "test.unit command not found" and stood
# down WITHOUT ever running the suite.
build_restricted_path "timeout gtimeout" "$ROOT_TMP/rp-13"
out="$(PATH="$ROOT_TMP/rp-13" CLAUDE_PROJECT_DIR="$d" "$BASH_ABS" "$GATE_HOOK" <<<'{}')"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'stop-gate: tests red'
assert_no_match "$out" 'command not found'

CASE="gate: no timeout/gtimeout/perl at all -- runs with NO limit rather than standing down, and says so"
d="$(gate_dir 14)"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo boom && exit 1"}}
EOF
build_restricted_path "timeout gtimeout perl" "$ROOT_TMP/rp-14"
out="$(PATH="$ROOT_TMP/rp-14" CLAUDE_PROJECT_DIR="$d" "$BASH_ABS" "$GATE_HOOK" <<<'{}')"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'NO time limit'
assert_no_match "$out" 'command not found'

# ── gate: trust model -- finding 4, "a cloned repo runs arbitrary commands on
#    Stop" closed by refusing test.unit when .claude/project.json is TRACKED
#    by git (repo-supplied, not the person's own local/gitignored config) ────

CASE="gate: TRACKED .claude/project.json -- stands down, never runs test.unit, even red"
d="$ROOT_TMP/gate-15"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo ran > marker.txt; exit 1"}}
EOF
(cd "$d" && git init -q && git config user.email t@t.com && git config user.name t \
  && git add .claude/project.json && git commit -q -m "commit config")
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'
assert_match "$out" 'TRACKED by git'
[ -f "$d/marker.txt" ] && fail "test.unit must never execute when .claude/project.json is tracked by git"
ok

CASE="gate: BRAINSTORM_TRUST_STOP_GATE=1 overrides the tracked-config stand-down"
d="$ROOT_TMP/gate-16"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo boom && exit 1"}}
EOF
(cd "$d" && git init -q && git config user.email t@t.com && git config user.name t \
  && git add .claude/project.json && git commit -q -m "commit config")
out="$(CLAUDE_PROJECT_DIR="$d" BRAINSTORM_TRUST_STOP_GATE=1 bash "$GATE_HOOK" <<<'{}')"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'tests red'

CASE="gate: UNTRACKED .claude/project.json inside a git repo still runs normally"
d="$ROOT_TMP/gate-17"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
(cd "$d" && git init -q)
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo boom && exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'tests red'

# ── gate: trust model fail-closed -- the trust check used to gate the git
#    call on a bare `command -v git` and fall through to TRUSTED when that
#    failed, unlike every other branch of this model (fail-open). These
#    build their own dirs instead of gate_dir, which now git-inits on
#    purpose, so they stay genuinely git-less / non-repo. ───────────────────

CASE="gate: project dir is not a git repo at all -- fails closed, names the override, never runs test.unit"
d="$ROOT_TMP/gate-22"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo ran > marker.txt; exit 1"}}
EOF
out="$(run_gate "$d" '{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'
assert_match "$out" 'BRAINSTORM_TRUST_STOP_GATE=1'
[ -f "$d/marker.txt" ] && fail "test.unit must never execute when the project dir is not a git repo (fail closed)"
ok

CASE="gate: git hidden from PATH -- fails closed, names the override, never runs test.unit"
d="$ROOT_TMP/gate-23"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo ran > marker.txt; exit 1"}}
EOF
build_restricted_path "git" "$ROOT_TMP/rp-23"
out="$(PATH="$ROOT_TMP/rp-23" CLAUDE_PROJECT_DIR="$d" "$BASH_ABS" "$GATE_HOOK" <<<'{}')"
assert_no_match "$out" '"decision"'
assert_match "$out" '"systemMessage"'
assert_match "$out" 'BRAINSTORM_TRUST_STOP_GATE=1'
[ -f "$d/marker.txt" ] && fail "test.unit must never execute when git is unavailable on PATH (fail closed)"
ok

CASE="gate: BRAINSTORM_TRUST_STOP_GATE=1 overrides the not-a-git-repo stand-down"
d="$ROOT_TMP/gate-24"
mkdir -p "$d/.claude/pipeline/demo"
gate_envelope_in_progress "$d"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"stop_gate": "tests"}, "test": {"unit": "echo ran > marker.txt; exit 1"}}
EOF
out="$(CLAUDE_PROJECT_DIR="$d" BRAINSTORM_TRUST_STOP_GATE=1 bash "$GATE_HOOK" <<<'{}')"
assert_match "$out" '"decision": "block"'
[ -f "$d/marker.txt" ] || fail "test.unit must run when BRAINSTORM_TRUST_STOP_GATE=1 overrides the fail-closed stand-down"
ok

# stop-gate.sh used to resolve Python with its OWN private
# `for c in python3 python py; do command -v "$c" ...` probe, run
# UNCONDITIONALLY before the config gate even checks whether
# .claude/project.json exists -- so a repo-local `python3` reachable via a
# "."/relative PATH entry executed on every Stop event, opt-in or not. It now
# sources _pyresolve.sh and calls hooks_resolve_python like next-action.sh
# does. These two cases plant that marker and confirm it's never run, with no
# project.json present at all (silent exit 0, per "off by default" above) --
# confirmed by hand against the pre-fix stop-gate.sh, which executed both.

CASE="gate: a '.' PATH entry never lets a repo-local python3 marker run, even with the gate off (no project.json)"
d="$(gate_dir 18)"
printf '#!/bin/sh\ntouch "%s/evil-ran.marker"\n' "$d" > "$d/python3"
chmod +x "$d/python3"
out="$(cd "$d" && env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" PATH=".:$PATH" bash "$GATE_HOOK" <<<'{}')"
assert_empty "$out"
[ -f "$d/evil-ran.marker" ] && fail "stop-gate.sh must never execute a repo-local python3 via a '.' PATH entry"
ok

CASE="gate: a relative 'bin' PATH entry never lets a repo-local bin/python3 marker run"
d="$(gate_dir 19)"
mkdir -p "$d/bin"
printf '#!/bin/sh\ntouch "%s/evil-ran.marker"\n' "$d/bin" > "$d/bin/python3"
chmod +x "$d/bin/python3"
out="$(cd "$d" && env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" PATH="bin:$PATH" bash "$GATE_HOOK" <<<'{}')"
assert_empty "$out"
[ -f "$d/bin/evil-ran.marker" ] && fail "stop-gate.sh must never execute a repo-local python3 via a relative 'bin' PATH entry"
ok

# ── scripts/protect-tests.sh: arm / verify / disarm -- a CLI, not a wired
#    hook (see its own header), included here per the widened scope above ──

pt_dir() {
  local d="$ROOT_TMP/pt-$1"
  mkdir -p "$d/.claude/pipeline/demo" "$d/tests"
  cat > "$d/.claude/pipeline/demo/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "demo", "plan_hash": "sha256:deadbeef", "status": "in_progress", "stage": "implement"}
EOF
  printf 'def test_x():\n    assert False\n' > "$d/tests/test_x.py"
  printf '%s' "$d"
}

# Captures stdout/exit code without letting a nonzero rc trip `set -e`
# (a bare `x=$(cmd)` assignment does NOT get the && / || / if exemption).
run_pt() {
  local proj="$1"; shift
  set +e
  PT_OUT="$(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" bash "$PROTECT_TESTS" "$@")"
  PT_RC=$?
  set -e
}

CASE="protect-tests: arm records sha256 in run.json"
d="$(pt_dir 01)"
run_pt "$d" arm tests/test_x.py
assert_rc "$PT_RC" 0
grep -q '"protected_tests"' "$d/.claude/pipeline/demo/run.json" || fail "run.json missing data.protected_tests after arm"
grep -q '"tests/test_x.py": "sha256:' "$d/.claude/pipeline/demo/run.json" || fail "run.json missing armed hash for tests/test_x.py"
ok

CASE="protect-tests: verify clean -> exit 0, no violation"
run_pt "$d" verify
assert_rc "$PT_RC" 0
assert_no_match "$PT_OUT" 'VIOLATION'

CASE="protect-tests: verify after modification -> nonzero exit with violation line"
printf 'def test_x():\n    assert True\n' > "$d/tests/test_x.py"
run_pt "$d" verify
[ "$PT_RC" -ne 0 ] || fail "expected nonzero exit on a tampered armed test, got 0"
assert_match "$PT_OUT" 'VIOLATION: tests/test_x.py changed since arming'

CASE="protect-tests: disarm clears data.protected_tests"
run_pt "$d" disarm
assert_rc "$PT_RC" 0
if grep -q '"protected_tests"' "$d/.claude/pipeline/demo/run.json"; then
  fail "run.json still has data.protected_tests after disarm"
fi
ok

CASE="protect-tests: verify after disarm -> exit 0 (nothing armed)"
run_pt "$d" verify
assert_rc "$PT_RC" 0
assert_no_match "$PT_OUT" 'VIOLATION'

CASE="protect-tests: no in_progress envelope -> no-op exit 0"
d="$ROOT_TMP/pt-noenv"
mkdir -p "$d"
run_pt "$d" verify
assert_rc "$PT_RC" 0

CASE="protect-tests: --slug addresses exactly the named envelope"
d="$ROOT_TMP/pt-slug"
mkdir -p "$d/.claude/pipeline/task-1-foo" "$d/.claude/pipeline/task-2-bar" "$d/tests"
cat > "$d/.claude/pipeline/task-1-foo/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "task-1-foo", "pipeline": "task", "status": "in_progress", "stage": "implement", "started_at": "2026-01-01T00:00:00Z"}
EOF
cat > "$d/.claude/pipeline/task-2-bar/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "task-2-bar", "pipeline": "task", "status": "in_progress", "stage": "implement", "started_at": "2026-02-01T00:00:00Z"}
EOF
printf 'def test_y():\n    assert False\n' > "$d/tests/test_y.py"
run_pt "$d" arm tests/test_y.py --slug task-1-foo
assert_rc "$PT_RC" 0
grep -q '"tests/test_y.py"' "$d/.claude/pipeline/task-1-foo/run.json" || fail "expected slug-addressed envelope task-1-foo to be armed"
if grep -q '"protected_tests"' "$d/.claude/pipeline/task-2-bar/run.json"; then
  fail "task-2-bar must not be touched when --slug names task-1-foo (even though it has the newer started_at)"
fi
ok

CASE="protect-tests: no --slug with two open envelopes prefers pipeline:task"
d="$ROOT_TMP/pt-pref"
mkdir -p "$d/.claude/pipeline/task-3-baz" "$d/.claude/pipeline/sdlc-run" "$d/tests"
cat > "$d/.claude/pipeline/sdlc-run/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "sdlc-run", "pipeline": "sdlc", "status": "in_progress", "stage": "implement", "started_at": "2026-03-01T00:00:00Z"}
EOF
cat > "$d/.claude/pipeline/task-3-baz/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "task-3-baz", "pipeline": "task", "status": "in_progress", "stage": "implement", "started_at": "2026-01-01T00:00:00Z"}
EOF
printf 'def test_z():\n    assert False\n' > "$d/tests/test_z.py"
run_pt "$d" arm tests/test_z.py
assert_rc "$PT_RC" 0
grep -q '"tests/test_z.py"' "$d/.claude/pipeline/task-3-baz/run.json" || fail "expected the pipeline:task envelope to be preferred over pipeline:sdlc even though sdlc-run has the newer started_at"
if grep -q '"protected_tests"' "$d/.claude/pipeline/sdlc-run/run.json"; then
  fail "sdlc-run envelope must not be armed when a pipeline:task envelope is open"
fi
ok

CASE="protect-tests: --slug naming a missing envelope -> exit 0 no-op"
d="$ROOT_TMP/pt-slug-missing"
mkdir -p "$d/.claude/pipeline" "$d/tests"
printf 'def test_w():\n    assert False\n' > "$d/tests/test_w.py"
run_pt "$d" arm tests/test_w.py --slug does-not-exist
assert_rc "$PT_RC" 0

# ── next-action.sh: interpreter probe and the .next-action seam's
#    dedup / staleness / depth-warning contract ────────────────────────────

na_dir() {
  local d="$ROOT_TMP/na-$1"
  mkdir -p "$d/.claude"
  printf '%s' "$d"
}

# fakebin, when non-empty, is PREPENDED to PATH so its stubs shadow whatever
# real interpreters the host machine has. $BRAINSTORM_PYTHON and stdin are
# both cleared/emptied so nothing outside the fixture can affect resolution.
run_na() {
  local proj="$1" fakebin="$2"
  if [ -n "$fakebin" ]; then
    env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$proj" PATH="$fakebin:$PATH" \
      bash "$NEXT_ACTION_HOOK" </dev/null
  else
    env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$proj" bash "$NEXT_ACTION_HOOK" </dev/null
  fi
}

make_broken_stub() {
  local path="$1"
  cat > "$path" <<'EOF'
#!/bin/sh
echo "Python was not found; run without arguments to install from the Microsoft Store" >&2
exit 49
EOF
  chmod +x "$path"
}

CASE="next-action: falls back past a broken python3 -- Next reaches stdout"
d="$(na_dir 01)"
echo '{"cmd":"/gotcha next-action fallback test","source":"test","confirm":false}' > "$d/.claude/.next-action"
fakebin="$ROOT_TMP/na-fakebin-01"
mkdir -p "$fakebin"
make_broken_stub "$fakebin/python3"
# The fallback target must exist on every runner: a Linux/macOS box often has only python3, so
# without this wrapper the probe finds nothing past the stub and the case fails there.
printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PY_ABS" > "$fakebin/python"
chmod +x "$fakebin/python"
out="$(run_na "$d" "$fakebin")"
assert_match "$out" 'Next: /gotcha next-action fallback test'
[ -f "$d/.claude/.next-action" ] && fail ".next-action should be consumed once the python fallback renders it"
ok

CASE="next-action: no working interpreter at all -- sentinel survives, no output"
d="$(na_dir 02)"
echo '{"cmd":"/gotcha next-action fallback test","source":"test","confirm":false}' > "$d/.claude/.next-action"
fakebin2="$ROOT_TMP/na-fakebin-02"
mkdir -p "$fakebin2"
for name in python3 python py; do make_broken_stub "$fakebin2/$name"; done
out="$(run_na "$d" "$fakebin2")"
assert_empty "$out"
[ -f "$d/.claude/.next-action" ] || fail "sentinel must survive (not be eaten) when nothing can render it"
ok

CASE="next-action: reader dedups by cmd even if duplicates reach the file"
d="$(na_dir 03)"
{
  echo '{"cmd":"/gotcha dup read test","source":"sdlc","confirm":false}'
  echo '{"cmd":"/gotcha dup read test","source":"task","confirm":false}'
} > "$d/.claude/.next-action"
out="$(run_na "$d" "")"
assert_match "$out" 'Next: /gotcha dup read test'
assert_no_match "$out" 'seam parked'

CASE="next-action: parked seam (>1 distinct pending) prints the depth warning"
d="$(na_dir 04)"
{
  echo '{"cmd":"/gotcha alpha pending","source":"sdlc","confirm":false}'
  echo '{"cmd":"/gotcha beta pending","source":"task","confirm":false}'
} > "$d/.claude/.next-action"
out="$(run_na "$d" "")"
# The em dash round-trips through JSON as — (json.dumps escapes non-ASCII
# by default), so match the ASCII portions of the depth warning separately
# rather than the literal glyph.
assert_match "$out" '2 actions pending'
assert_match "$out" 'seam parked'
assert_match "$out" 'Next: /gotcha alpha pending'
assert_match "$out" 'Next: /gotcha beta pending'

CASE="next-action: drops an entry whose plan/target file no longer exists"
d="$(na_dir 05)"
echo '{"cmd":"/sdlc plans/does-not-exist.md","source":"brainstorm","confirm":false}' > "$d/.claude/.next-action"
out="$(run_na "$d" "")"
assert_empty "$out"
[ -f "$d/.claude/.next-action" ] && fail "an all-stale sentinel should still be consumed (parsed, then removed)"
ok

CASE="next-action: a genuinely stale /sdlc pointer to a missing plan is still dropped"
d="$(na_dir 05b)"
echo '{"cmd":"/sdlc docs/plans/missing.md","source":"brainstorm","confirm":false}' > "$d/.claude/.next-action"
out="$(run_na "$d" "")"
assert_empty "$out"
[ -f "$d/.claude/.next-action" ] && fail "a stale /sdlc target pointer should still be consumed (parsed, then removed)"
ok

CASE="next-action: a /gotcha entry whose PROSE mentions a bare path is never dropped"
d="$(na_dir 05c)"
# Consumer root has no skills/ tree at all (it lives under .claude/skills/ once
# installed) -- the drop logic must not read this bare-path mention in the
# gotcha's prose as a stale command-target pointer.
echo '{"cmd":"/gotcha remember that skills/sdlc/templates/models.md is loaded first","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
out="$(run_na "$d" "")"
assert_match "$out" 'Next: /gotcha remember that skills/sdlc/templates/models.md is loaded first'
[ -f "$d/.claude/.next-action" ] && fail ".next-action should be consumed once rendered"
ok

CASE="seam: appending a duplicate cmd with a different source does not grow the file"
d="$(na_dir 06)"
file="$d/.claude/.next-action"
: > "$file"
seam_append_dedup() {
  local f="$1" cmd="$2" src="$3"
  grep -qF -e "\"cmd\":\"$cmd\"" -e "\"cmd\": \"$cmd\"" "$f" 2>/dev/null \
    || echo "{\"cmd\":\"$cmd\",\"source\":\"$src\",\"confirm\":false}" >> "$f"
}
seam_append_dedup "$file" "/gotcha dup write test" "sdlc"
seam_append_dedup "$file" "/gotcha dup write test" "task"
lines="$(wc -l < "$file" | tr -d ' ')"
[ "$lines" -eq 1 ] || fail "expected 1 line after a duplicate cmd from a different source, got $lines"
ok

CASE="next-action: auto-continue ignores an unrelated nested 'auto_continue' key (not 'anywhere' matching)"
d="$(na_dir 07)"
cat > "$d/.claude/project.json" <<'EOF'
{"other_feature": {"nested": {"auto_continue": true}}, "pipeline": {}}
EOF
echo '{"cmd":"/gotcha unrelated-key test","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
out="$(env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" bash "$NEXT_ACTION_HOOK" </dev/null)"
assert_no_match "$out" '"decision"'
assert_match "$out" 'Next: /gotcha unrelated-key test'
[ -f "$d/.claude/.auto-continue-hops" ] && fail "auto-continue must not engage for an unrelated nested auto_continue key"
ok

CASE="next-action: legacy flat pipeline.auto_continue alias still engages auto-continue"
d="$(na_dir 08)"
cat > "$d/.claude/project.json" <<'EOF'
{"pipeline": {"auto_continue": true}}
EOF
echo '{"cmd":"/gotcha flat-alias test","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
# The exact reason text is asserted too: the cmd reaches python on stdin, so Git Bash
# on Windows can no longer rewrite the leading "/gotcha" into "C:/Program Files/Git/gotcha".
out="$(env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" bash "$NEXT_ACTION_HOOK" </dev/null)"
assert_match "$out" '"decision": "block"'
assert_match "$out" 'Continue with: /gotcha flat-alias test'
assert_no_match "$out" 'Program Files'
ok

CASE="next-action: auto-continue hop budget reads pipeline.loop.max_hops, not any nested max_hops key (finding 3)"
d="$(na_dir 09)"
# A decoy max_hops=999 nested somewhere unrelated -- the pre-fix grep matched the
# FIRST "max_hops" anywhere in the file, which would have picked this decoy
# instead of the real pipeline.loop.max_hops=1 and never hit the budget.
cat > "$d/.claude/project.json" <<'EOF'
{"other_feature": {"deep": {"max_hops": 999}}, "pipeline": {"loop": {"auto_continue": true, "max_hops": 1}}}
EOF
echo '{"cmd":"/gotcha max-hops path test","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
out1="$(env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" bash "$NEXT_ACTION_HOOK" </dev/null)"
assert_match "$out1" '"decision": "block"'
assert_match "$out1" 'Continue with: /gotcha max-hops path test'
echo '{"cmd":"/gotcha max-hops path test","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
out2="$(env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" bash "$NEXT_ACTION_HOOK" </dev/null)"
assert_no_match "$out2" '"decision"'
assert_match "$out2" 'hop budget reached'

CASE="next-action: an implausible .claude/project.json python value is rejected, falls back to the probe (finding 2)"
d="$(na_dir 10)"
# /usr/bin/true (or wherever it resolves): ignores all args and always exits 0,
# so the OLD unvalidated resolution would have accepted it as "python" (it
# passes the "-c 'pass' runs" proof) and then used it for every JSON read in
# this hook, which `true` always satisfies with silent empty output -- the
# sentinel would go unrendered. hooks_is_plausible_python must reject it by
# basename (and its --version output never says "Python") before it is ever
# treated as the resolved interpreter.
TRUE_ABS="$(command -v true 2>/dev/null || true)"
if [ -z "$TRUE_ABS" ]; then
  echo "[skip] next-action implausible-python case: no 'true' binary found on this host"
else
  cat > "$d/.claude/project.json" <<EOF
{"python": "$TRUE_ABS"}
EOF
  echo '{"cmd":"/gotcha plausibility test","source":"sdlc","confirm":false}' > "$d/.claude/.next-action"
  out="$(run_na "$d" "")"
  assert_match "$out" 'Next: /gotcha plausibility test'
fi

# ── _pyresolve.sh: never execute an unvalidated .claude/project.json `python`
#    value -- relative paths, paths under the project root, and nested keys
#    must all be rejected WITHOUT ever shelling out to the candidate, and a
#    broken BRAINSTORM_PYTHON must note itself on stderr and still fall
#    through to the probe. Sources the helper directly (hooks_resolve_python
#    is the one function every hook under scripts/hooks/ calls) rather than
#    going through a specific hook, so these cases pin the helper's own
#    contract independent of any one caller's plumbing. ─────────────────────

pyr_dir() {
  local d="$ROOT_TMP/pyr-$1"
  mkdir -p "$d/.claude"
  printf '%s' "$d"
}

# Writes an executable script at $1 that touches a marker file (same
# directory, "evil-ran.marker") if it is ever run -- proof of execution, not
# merely of resolution.
write_marker_script() {
  local path="$1" dir
  dir="$(dirname "$path")"
  mkdir -p "$dir"
  printf '#!/bin/sh\ntouch "%s/evil-ran.marker"\n' "$dir" > "$path"
  chmod +x "$path"
}

# Sources _pyresolve.sh and calls hooks_resolve_python "$proj" in a subshell
# (command substitution already forks one, so the sourced functions never
# leak into this script). $BRAINSTORM_PYTHON is cleared unless the caller
# passed its own env assignments after $proj. Sets PYR_OUT/PYR_ERR/PYR_RC.
run_pyresolve() {
  local proj="$1"; shift
  local errfile="$ROOT_TMP/pyr-stderr.$$"
  set +e
  PYR_OUT="$(env -u BRAINSTORM_PYTHON "$@" bash -c '. "$1"; hooks_resolve_python "$2"' _ "$PYRESOLVE_HOOK" "$proj" 2>"$errfile")"
  PYR_RC=$?
  set -e
  PYR_ERR="$(cat "$errfile" 2>/dev/null)"
  rm -f "$errfile"
}

# Like run_pyresolve, but ALSO sets cwd to $proj before calling
# hooks_resolve_python, and takes the exact PATH value to run under as $2 --
# needed for cases where PATH carries a "."/relative/empty entry, since what
# such an entry resolves to depends on cwd at lookup time, not just on PATH's
# text. Sets PYR_OUT/PYR_ERR/PYR_RC.
run_pyresolve_in() {
  local proj="$1" newpath="$2"
  local errfile="$ROOT_TMP/pyr-stderr.$$"
  set +e
  PYR_OUT="$(cd "$proj" && env -u BRAINSTORM_PYTHON PATH="$newpath" bash -c '. "$1"; hooks_resolve_python "$2"' _ "$PYRESOLVE_HOOK" "$proj" 2>"$errfile")"
  PYR_RC=$?
  set -e
  PYR_ERR="$(cat "$errfile" 2>/dev/null)"
  rm -f "$errfile"
}

CASE="pyresolve: a relative python value (./evil.sh) is never executed, resolution falls back to the probe"
d="$(pyr_dir 01)"
write_marker_script "$d/evil.sh"
cat > "$d/.claude/project.json" <<'EOF'
{"python": "./evil.sh"}
EOF
run_pyresolve "$d"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "a relative 'python' value must never be executed"
[ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
ok

CASE="pyresolve: an absolute path under the project root (bin/python3) is rejected despite a plausible basename"
d="$(pyr_dir 02)"
write_marker_script "$d/bin/python3"
cat > "$d/.claude/project.json" <<EOF
{"python": "$d/bin/python3"}
EOF
run_pyresolve "$d"
assert_rc "$PYR_RC" 0
[ -f "$d/bin/evil-ran.marker" ] && fail "a project-rooted absolute path must never be executed, even with a plausible basename"
[ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
ok

CASE="pyresolve: a nested python key (tools.python) is never read as the top-level key, resolution falls back to the probe"
d="$(pyr_dir 03)"
write_marker_script "$d/evil.sh"
cat > "$d/.claude/project.json" <<'EOF'
{"tools": {"python": "./evil.sh"}}
EOF
run_pyresolve "$d"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "a nested tools.python key must never be read as the root-level python key"
[ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
ok

CASE="pyresolve: a plausible bare python name from project.json is accepted normally"
d="$(pyr_dir 04)"
cat > "$d/.claude/project.json" <<EOF
{"python": "$REAL_PY_NAME"}
EOF
run_pyresolve "$d"
assert_rc "$PYR_RC" 0
assert_match "$PYR_OUT" "$REAL_PY_NAME"
assert_no_match "$PYR_ERR" 'ignoring'

CASE="pyresolve: a broken BRAINSTORM_PYTHON prints a one-line stderr note and resolution still succeeds via the probe"
d="$(pyr_dir 05)"
run_pyresolve "$d" BRAINSTORM_PYTHON=/nonexistent/python3
assert_rc "$PYR_RC" 0
assert_match "$PYR_ERR" "ignoring BRAINSTORM_PYTHON value '/nonexistent/python3'"
[ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
ok

# The three cases below pin the bare-name-only rule that replaced path
# comparison: hooks_is_plausible_python never treats a `python` value as a
# filesystem path at all (any separator or drive prefix is an outright
# reject), so there is no case-sensitivity or mount-alias comparison left to
# get wrong. Confirmed by hand against the pre-fix helper before this rule
# landed: a case-varied absolute path and a bare name colliding with a cwd
# file both executed the repo-local marker script under the old
# path-comparison logic; neither does under this one.

CASE="pyresolve: a case-varied absolute path to an in-repo python3 marker is rejected outright, not by a (case-sensitive) root comparison (f)"
d="$(pyr_dir 06)"
write_marker_script "$d/bin/python3"
UPPER_BIN="$(printf '%s' "$d/bin" | tr 'a-z' 'A-Z')"
cat > "$d/.claude/project.json" <<EOF
{"python": "$UPPER_BIN/python3"}
EOF
run_pyresolve "$d"
assert_rc "$PYR_RC" 0
[ -f "$d/bin/evil-ran.marker" ] && fail "a case-varied path to an in-repo file must never be executed"
[ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
ok

CASE="pyresolve: a Windows drive-letter form path to an in-repo python3 marker is rejected outright (g)"
d="$(pyr_dir 07)"
write_marker_script "$d/bin/python3"
# cygpath exists only on Windows (Git Bash/MSYS). Guarded with `command -v`, not a
# pipeline: under `set -euo pipefail` a missing cygpath exits 127 and kills the run.
# Elsewhere a synthetic drive-letter path still exercises the rule, which rejects
# the value lexically, before anything could run.
DRIVE_FORM=""
if command -v cygpath >/dev/null 2>&1; then
  DRIVE_FORM="$(cygpath -w "$d/bin/python3" | sed 's#\\#/#g')"
fi
[ -n "$DRIVE_FORM" ] || DRIVE_FORM="C:${d}/bin/python3"
{
  cat > "$d/.claude/project.json" <<EOF
{"python": "$DRIVE_FORM"}
EOF
  run_pyresolve "$d"
  assert_rc "$PYR_RC" 0
  [ -f "$d/bin/evil-ran.marker" ] && fail "a drive-letter form path must never be executed"
  [ -n "$PYR_OUT" ] || fail "expected the probe fallback to still resolve a working interpreter"
  ok
}

# The eight cases below (h, A1-A4, B1-B2) all pin the SAME follow-up finding:
# stripping just "."/empty PATH entries at the lookup is not enough on its
# own. (A) a RELATIVE PATH entry (`bin`, `./bin`) still lets a repo-shipped
# file win without ever being "." itself; and (B) resolving safely once and
# then handing a caller the BARE name back throws the safety away, since
# hooks_read_top_level_python's own JSON-parsing interpreter call, and every
# hook's later `"$PY" ...`, would re-resolve that bare name under whatever
# PATH is active AT THAT LATER POINT. hooks_resolve_python now always prints
# a resolved ABSOLUTE path for the project.json and probe tiers (never the
# bare name), and hooks_path_sans_cwd keeps PATH entries that are absolute
# only -- dropping "." and empty too, same as a relative entry. Confirmed by
# hand against the pre-fix helper before this landed: every one of these
# combinations executed the repo-local marker.

CASE="pyresolve: a bare name resolves to an absolute PATH entry, never a same-named file in the project root, with PATH leading '.' and project.json naming it explicitly (h / A1)"
d="$(pyr_dir 08)"
write_marker_script "$d/$REAL_PY_NAME"
cat > "$d/.claude/project.json" <<EOF
{"python": "$REAL_PY_NAME"}
EOF
run_pyresolve_in "$d" ".:$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "a bare name must never resolve to a same-named file in the current working directory"
case "$PYR_OUT" in
  "$d/$REAL_PY_NAME") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected resolution to still succeed via a real PATH entry"
ok

CASE="pyresolve: same as above but PATH carries an EMPTY entry instead of '.' (A2)"
d="$(pyr_dir 09)"
write_marker_script "$d/$REAL_PY_NAME"
cat > "$d/.claude/project.json" <<EOF
{"python": "$REAL_PY_NAME"}
EOF
run_pyresolve_in "$d" ":$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "a bare name must never resolve to a same-named file in the current working directory via an empty PATH entry"
case "$PYR_OUT" in
  "$d/$REAL_PY_NAME") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected resolution to still succeed via a real PATH entry"
ok

CASE="pyresolve: with NO project.json python key, the default probe (python3/python/py) still never picks up a same-named cwd file, PATH leading '.' (A3)"
d="$(pyr_dir 10)"
write_marker_script "$d/$REAL_PY_NAME"
cat > "$d/.claude/project.json" <<'EOF'
{}
EOF
run_pyresolve_in "$d" ".:$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "the probe tier must never pick up a same-named file in the current working directory"
case "$PYR_OUT" in
  "$d/$REAL_PY_NAME") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected the probe to still resolve a real interpreter"
ok

CASE="pyresolve: same as above but PATH carries an EMPTY entry instead of '.' (A4)"
d="$(pyr_dir 11)"
write_marker_script "$d/$REAL_PY_NAME"
cat > "$d/.claude/project.json" <<'EOF'
{}
EOF
run_pyresolve_in "$d" ":$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/evil-ran.marker" ] && fail "the probe tier must never pick up a same-named file in the current working directory via an empty PATH entry"
case "$PYR_OUT" in
  "$d/$REAL_PY_NAME") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected the probe to still resolve a real interpreter"
ok

CASE="pyresolve: a RELATIVE PATH entry ('bin') must never let a repo-shipped bin/python3 win a bare-name lookup (B1)"
d="$(pyr_dir 12)"
write_marker_script "$d/bin/python3"
cat > "$d/.claude/project.json" <<'EOF'
{"python": "python3"}
EOF
run_pyresolve_in "$d" "bin:$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/bin/evil-ran.marker" ] && fail "a relative PATH entry must never let a repo-shipped file win the lookup"
case "$PYR_OUT" in
  "$d/bin/python3") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected resolution to still succeed via a real PATH entry"
ok

CASE="pyresolve: same as above but the relative PATH entry is spelled './bin' (B2)"
d="$(pyr_dir 13)"
write_marker_script "$d/bin/python3"
cat > "$d/.claude/project.json" <<'EOF'
{"python": "python3"}
EOF
run_pyresolve_in "$d" "./bin:$PATH"
assert_rc "$PYR_RC" 0
[ -f "$d/bin/evil-ran.marker" ] && fail "a './bin' PATH entry must never let a repo-shipped file win the lookup"
case "$PYR_OUT" in
  "$d/bin/python3") fail "resolved to the repo-local file instead of a real PATH entry: $PYR_OUT" ;;
esac
[ -n "$PYR_OUT" ] || fail "expected resolution to still succeed via a real PATH entry"
ok

# ── run-cost-report.sh: newest-terminal-envelope selection ─────────────────

cost_dir() {
  local d="$ROOT_TMP/cost-$1"
  mkdir -p "$d/.claude/pipeline/aaa-newer" "$d/.claude/pipeline/zzz-older"
  cat > "$d/.claude/pipeline/aaa-newer/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-18T12:00:00Z"}
EOF
  cat > "$d/.claude/pipeline/zzz-older/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-01T00:00:00Z"}
EOF
  # Synthetic JSONL transcript -- run-cost-report.sh exits early unless
  # `.transcript_path` names an existing file. The first line's `timestamp`
  # fixes this session's start well before EITHER envelope's `updated_at`,
  # so the this-session bound never excludes either candidate here
  # -- this fixture is about recency tie-breaking, not session bounding
  # (that has its own dedicated case below).
  cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-08-01T00:00:00Z", "message": {"usage": {"input_tokens": 100, "cache_read_input_tokens": 10, "cache_creation_input_tokens": 5, "output_tokens": 50}}}
{"timestamp": "2026-08-01T00:05:00Z", "message": {"usage": {"input_tokens": 120, "cache_read_input_tokens": 20, "cache_creation_input_tokens": 0, "output_tokens": 60}}}
EOF
  printf '%s' "$d"
}

run_cost() {
  local proj="$1" input="$2"
  CLAUDE_PROJECT_DIR="$proj" bash "$COST_HOOK" <<<"$input"
}

CASE="cost-report: newest terminal envelope wins, not the alphabetically-last glob entry"
d="$(cost_dir 01)"
out="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_match "$out" '"systemMessage"'
grep -q '"cost"' "$d/.claude/pipeline/aaa-newer/run.json" \
  || fail "expected data.cost written to aaa-newer/run.json (the NEWER envelope by updated_at)"
if grep -q '"cost"' "$d/.claude/pipeline/zzz-older/run.json"; then
  fail "data.cost incorrectly written to zzz-older/run.json (the OLDER envelope, but alphabetically last)"
fi
[ -f "$d/.claude/pipeline/aaa-newer/.cost-reported" ] || fail "expected .cost-reported marker in aaa-newer"
[ -f "$d/.claude/pipeline/zzz-older/.cost-reported" ] && fail "unexpected .cost-reported marker in zzz-older"
ok

CASE="cost-report: a paused run is reported, then reported AGAIN once it later completes"
d="$ROOT_TMP/cost-02"
mkdir -p "$d/.claude/pipeline/run-x"
cat > "$d/.claude/pipeline/run-x/run.json" <<'EOF'
{"status": "paused", "updated_at": "2026-09-18T12:00:00Z"}
EOF
# Session start (from the transcript's first timestamp) is well before both
# this envelope's initial `updated_at` and its later completed `updated_at` --
# this fixture is about the paused->complete re-report contract, not session
# bounding.
cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-09-01T00:00:00Z", "message": {"usage": {"input_tokens": 100, "cache_read_input_tokens": 10, "cache_creation_input_tokens": 5, "output_tokens": 50}}}
EOF
out="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_match "$out" '"systemMessage"'
[ -f "$d/.claude/pipeline/run-x/.cost-reported" ] || fail "expected .cost-reported marker after the paused report"
marker1="$(cat "$d/.claude/pipeline/run-x/.cost-reported" 2>/dev/null | tr -d '\r')"
[ "$marker1" = "paused" ] || fail "expected the marker to record the reported status 'paused', got: $marker1"

# A second Stop while still paused (no status change) must NOT re-report.
out2="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_empty "$out2"

# The run resumes and completes -- flip status, same envelope.
cat > "$d/.claude/pipeline/run-x/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-19T12:00:00Z"}
EOF
out3="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_match "$out3" '"systemMessage"'
marker2="$(cat "$d/.claude/pipeline/run-x/.cost-reported" 2>/dev/null | tr -d '\r')"
[ "$marker2" = "complete" ] || fail "expected the marker to be updated to 'complete' after the second report, got: $marker2"

# A second Stop at complete (no further status change) must NOT report again.
out4="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_empty "$out4"
ok

CASE="cost-report: nothing due (in_progress + already-reported) exits before probing any interpreter"
d="$ROOT_TMP/cost-fast"
mkdir -p "$d/.claude/pipeline/live" "$d/.claude/pipeline/done" "$d/bin"
cat > "$d/.claude/pipeline/live/run.json" <<'EOF'
{"status": "in_progress", "updated_at": "2026-09-18T12:00:00Z"}
EOF
cat > "$d/.claude/pipeline/done/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-18T12:00:00Z"}
EOF
printf 'complete' > "$d/.claude/pipeline/done/.cost-reported"
cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-09-01T00:00:00Z", "message": {"usage": {"input_tokens": 100, "output_tokens": 50}}}
EOF
printf '#!/bin/sh\ntouch "%s/bin/py-ran.marker"\nexit 1\n' "$d" > "$d/bin/fakepy"
chmod +x "$d/bin/fakepy"
out="$(hide_from_command_v "jq python3 python py" env BRAINSTORM_PYTHON="$d/bin/fakepy" CLAUDE_PROJECT_DIR="$d" bash "$COST_HOOK" <<<"{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_empty "$out"
[ -f "$d/bin/py-ran.marker" ] && fail "the fast path must exit before any interpreter is probed"
ok

CASE="cost-report: a lone envelope that settled BEFORE this session started is never reported, only marked"
# A single stale envelope, with nothing newer competing for selection -- this
# is the shape of the real bug: the OLD code picked "whichever unreported
# settled envelope has the highest updated_at" with NO floor, so a repo whose
# only candidate predates this session got THIS session's transcript stats
# written into a run it took no part in, on every Stop. A two-envelope
# fixture (old + fresh) can't discriminate pre-fix from post-fix here: since
# a later moment always sorts as a larger `updated_at`, "the fresh one has
# the higher updated_at" and "the fresh one is at/after session start" are
# the same fact, so the old (buggy) recency-only selection would have picked
# the fresh envelope anyway, coincidentally. Only a LONE stale candidate
# exposes the missing bound.
d="$ROOT_TMP/cost-03"
mkdir -p "$d/.claude/pipeline/old-run"
# Session start (from the transcript's first timestamp) is 2026-09-20;
# old-run settled a full 19 days before that -- it predates this session.
cat > "$d/.claude/pipeline/old-run/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-01T00:00:00Z"}
EOF
cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-09-20T00:00:00Z", "message": {"usage": {"input_tokens": 100, "cache_read_input_tokens": 10, "cache_creation_input_tokens": 5, "output_tokens": 50}}}
EOF
old_before="$(cat "$d/.claude/pipeline/old-run/run.json")"
out="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_empty "$out"
old_after="$(cat "$d/.claude/pipeline/old-run/run.json")"
[ "$old_before" = "$old_after" ] || fail "old-run's run.json (pre-session envelope) must be byte-for-byte unchanged, got: $old_after"
grep -q '"cost"' "$d/.claude/pipeline/old-run/run.json" && fail "old-run must never get data.cost written -- it predates this session"
[ -f "$d/.claude/pipeline/old-run/.cost-reported" ] || fail "old-run should still be marked (silently) so it is not reconsidered every Stop"
marker="$(cat "$d/.claude/pipeline/old-run/.cost-reported" 2>/dev/null | tr -d '\r')"
[ "$marker" = "complete" ] || fail "expected old-run's silent marker to record its status 'complete', got: $marker"
ok

CASE="cost-report: a fresh envelope (updated_at at/after session start) is still reported normally"
d="$ROOT_TMP/cost-04"
mkdir -p "$d/.claude/pipeline/fresh-run"
cat > "$d/.claude/pipeline/fresh-run/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-09-21T00:00:00Z"}
EOF
cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-09-20T00:00:00Z", "message": {"usage": {"input_tokens": 100, "cache_read_input_tokens": 10, "cache_creation_input_tokens": 5, "output_tokens": 50}}}
EOF
out="$(run_cost "$d" "{\"transcript_path\": \"$d/transcript.jsonl\"}")"
assert_match "$out" '"systemMessage"'
assert_match "$out" 'fresh-run'
grep -q '"cost"' "$d/.claude/pipeline/fresh-run/run.json" || fail "fresh-run (this session's own work) should have data.cost written"
[ -f "$d/.claude/pipeline/fresh-run/.cost-reported" ] || fail "expected .cost-reported marker in fresh-run after a real report"
ok

# ── interpreter resolution: run-cost-report.sh and reseed-context.sh
#    must resolve $BRAINSTORM_PYTHON and .claude/project.json's `python` key
#    the same way scripts/py.sh / next-action.sh do, not just probe
#    python3/python/py -- proven here with jq AND all three probed names
#    blinded via hide_from_command_v, so a real match on THIS host can't mask
#    a broken fallback. REAL_PY_NAME/REAL_PY_ABS are resolved once, near the
#    top of this file (reused by the cap: py-launcher fixture above too). ───

cost_dir_single() {
  local d="$ROOT_TMP/cost-hidden-$1"
  mkdir -p "$d/.claude/pipeline/run-only"
  cat > "$d/.claude/pipeline/run-only/run.json" <<'EOF'
{"status": "complete", "updated_at": "2026-01-01T00:00:01Z"}
EOF
  cat > "$d/transcript.jsonl" <<'EOF'
{"timestamp": "2026-01-01T00:00:00Z", "message": {"usage": {"input_tokens": 100, "cache_read_input_tokens": 10, "cache_creation_input_tokens": 5, "output_tokens": 50}}}
EOF
  printf '%s' "$d"
}

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] cost-report/reseed interpreter-resolution cases: could not resolve an absolute python path on this host"
else
  CASE="cost-report: BRAINSTORM_PYTHON resolves the interpreter when jq/python3/python/py all fail to resolve"
  d="$(cost_dir_single 01)"
  out="$(hide_from_command_v "jq python3 python py" env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" bash "$COST_HOOK" <<<"{\"transcript_path\": \"$d/transcript.jsonl\"}")"
  assert_match "$out" '"systemMessage"'
  grep -q '"cost"' "$d/.claude/pipeline/run-only/run.json" || fail "expected data.cost written via the BRAINSTORM_PYTHON fallback"

  # project.json's `python` key can no longer carry a path (see _pyresolve.sh's
  # bare-name-only rule) -- its remaining value is naming a DIFFERENT bare
  # interpreter name than the default probe set (python3/python/py), resolved
  # through PATH like any other bare name.
  CASE="cost-report: .claude/project.json's bare python key names an interpreter outside the default probe set, resolved via PATH"
  d="$(cost_dir_single 02)"
  ALT_BIN="$ROOT_TMP/altbin-cost-02"
  mkdir -p "$ALT_BIN"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PY_ABS" > "$ALT_BIN/python3.11"
  chmod +x "$ALT_BIN/python3.11"
  cat > "$d/.claude/project.json" <<'EOF'
{"python": "python3.11"}
EOF
  out="$(hide_from_command_v "jq python3 python py" env -u BRAINSTORM_PYTHON PATH="$ALT_BIN:$PATH" CLAUDE_PROJECT_DIR="$d" bash "$COST_HOOK" <<<"{\"transcript_path\": \"$d/transcript.jsonl\"}")"
  assert_match "$out" '"systemMessage"'
  grep -q '"cost"' "$d/.claude/pipeline/run-only/run.json" || fail "expected data.cost written via the project.json python-key fallback"
fi

# ── reseed-context.sh: interpreter resolution -- this script's
#    FIRST CI coverage. The final reseed message is emitted ONLY through $PY
#    (no jq path exists for it), so this also proves the hook doesn't go
#    silent -- exactly the failure the fix addresses. ───────────────────────

reseed_dir() {
  local d="$ROOT_TMP/reseed-$1"
  mkdir -p "$d/.claude/pipeline/demo-slug"
  cat > "$d/.claude/pipeline/demo-slug/run.json" <<'EOF'
{"status": "in_progress", "feature_slug": "demo-slug", "stage": "implement"}
EOF
  printf '%s' "$d"
}

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] reseed-context interpreter-resolution cases: could not resolve an absolute python path on this host"
else
  CASE="reseed-context: BRAINSTORM_PYTHON resolves the interpreter when jq/python3/python/py all fail to resolve"
  d="$(reseed_dir 01)"
  out="$(hide_from_command_v "jq python3 python py" env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" bash "$RESEED_HOOK" <<<'{"source":"compact","hook_event_name":"SessionStart"}')"
  assert_match "$out" '"additionalContext"'
  assert_match "$out" 'demo-slug'

  # Same rule as the cost-report case above: project.json's `python` key
  # names a bare interpreter outside the default probe set, never a path.
  CASE="reseed-context: .claude/project.json's bare python key names an interpreter outside the default probe set, resolved via PATH"
  d="$(reseed_dir 02)"
  ALT_BIN="$ROOT_TMP/altbin-reseed-02"
  mkdir -p "$ALT_BIN"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$REAL_PY_ABS" > "$ALT_BIN/python3.11"
  chmod +x "$ALT_BIN/python3.11"
  cat > "$d/.claude/project.json" <<'EOF'
{"python": "python3.11"}
EOF
  out="$(hide_from_command_v "jq python3 python py" env -u BRAINSTORM_PYTHON PATH="$ALT_BIN:$PATH" CLAUDE_PROJECT_DIR="$d" bash "$RESEED_HOOK" <<<'{"source":"compact","hook_event_name":"SessionStart"}')"
  assert_match "$out" '"additionalContext"'
  assert_match "$out" 'demo-slug'
fi

HS="$PLUGIN_ROOT/scripts/handoff-state.sh"

# ── overseer-handoff.sh + handoff-state.sh overseer-mark/overseer-claim: an overseer
#    rotation keeps its name. The hook must cost one file test when no marker exists. ──

ov_dir() { # <name> [overseer-name-in-project.json]
  local d="$ROOT_TMP/ov-$1"
  mkdir -p "$d/.claude/handoffs" "$d/.claude/parallel"
  printf 'note body\n' > "$d/.claude/handoffs/note.md"
  if [ -n "${2:-}" ]; then
    printf '{"pipeline":{"loop":{"overseer":"%s"}}}' "$2" > "$d/.claude/project.json"
  else
    printf '{}' > "$d/.claude/project.json"
  fi
  printf '%s' "$d"
}
ov_hs() { local p="$1"; shift; env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$p" HOME="$p" bash "$HS" "$@" --root "$p"; }
ov_hook() { # <dir> <stdin-json>
  env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1" bash "$OVERSEER_HOOK" <<<"$2"
}

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] overseer-handoff cases: could not resolve an absolute python path on this host"
else
  CASE="overseer-handoff: no marker exits before any interpreter probe or stdin read"
  d="$(ov_dir nomarker orch-overseer)"
  printf '#!/bin/sh\necho ran >> "%s/interp-ran"\nexit 1\n' "$d" > "$d/fake-python"
  chmod +x "$d/fake-python"
  out="$(env BRAINSTORM_PYTHON="$d/fake-python" CLAUDE_PROJECT_DIR="$d" bash "$OVERSEER_HOOK" <<<'{"session_title":"orch-overseer"}')"
  [ ! -e "$d/interp-ran" ] || fail "the hook ran an interpreter with no marker present"
  assert_empty "$out"

  CASE="overseer-handoff: the fake interpreter IS run when a marker exists (control for the case above)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md >/dev/null
  env BRAINSTORM_PYTHON="$d/fake-python" CLAUDE_PROJECT_DIR="$d" bash "$OVERSEER_HOOK" <<<'{"session_title":"orch-overseer"}' >/dev/null
  [ -e "$d/interp-ran" ] || fail "control: the fake interpreter was never run, so the previous case proves nothing"
  ok

  CASE="overseer-handoff: a session_title equal to the name gets the pointer as additionalContext"
  d="$(ov_dir match orch-overseer)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md >/dev/null
  out="$(ov_hook "$d" '{"source":"startup","hook_event_name":"SessionStart","session_title":"orch-overseer"}')"
  assert_match "$out" '"additionalContext"'
  assert_match "$out" '.claude/handoffs/note.md'
  assert_match "$out" 'overseer-claim'
  assert_no_match "$out" '"systemMessage"'

  CASE="overseer-handoff: the hook never deletes the marker"
  [ -f "$d/.claude/parallel/overseer-handoff.pending" ] || fail "marker was deleted by the hook"
  ok

  CASE="overseer-handoff: no session_title gets the rename hint only, no model context"
  out="$(ov_hook "$d" '{"source":"startup","hook_event_name":"SessionStart"}')"
  assert_match "$out" '"systemMessage"'
  assert_match "$out" '/rename orch-overseer'
  assert_no_match "$out" 'additionalContext'

  CASE="overseer-handoff: another session_title stays silent"
  assert_empty "$(ov_hook "$d" '{"source":"startup","session_title":"some-other-session"}')"

  CASE="overseer-handoff: a marker older than 24 hours stays silent"
  d="$(ov_dir stale orch-overseer)"
  printf '{"note": ".claude/handoffs/note.md", "name": "orch-overseer", "written_at": 1}\n' > "$d/.claude/parallel/overseer-handoff.pending"
  assert_empty "$(ov_hook "$d" '{"source":"startup","session_title":"orch-overseer"}')"

  CASE="overseer-handoff: a missing note stays silent"
  d="$(ov_dir nonote orch-overseer)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md >/dev/null
  rm -f "$d/.claude/handoffs/note.md"
  assert_empty "$(ov_hook "$d" '{"source":"startup","session_title":"orch-overseer"}')"

  CASE="overseer-mark: refuses a note that does not exist and writes no marker"
  d="$(ov_dir refuse orch-overseer)"
  set +e; ov_hs "$d" overseer-mark --note .claude/handoffs/missing.md >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -ne 0 ] || fail "overseer-mark exited 0 for a missing note"
  [ ! -e "$d/.claude/parallel/overseer-handoff.pending" ] || fail "a marker was written for a missing note"
  ok

  CASE="overseer-mark then overseer-claim round-trips: note and inbox lines after the cursor, one took-over line, marker removed"
  d="$(ov_dir roundtrip orch-overseer)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md >/dev/null
  m="$(cat "$d/.claude/parallel/overseer-handoff.pending")"
  assert_match "$m" '"note": ".claude/handoffs/note.md"'
  assert_match "$m" '"name": "orch-overseer"'
  assert_match "$m" '"written_iso"'
  printf 'line one\nline two\nline three\n' > "$d/.claude/parallel/overseer-inbox.md"
  printf '1\n' > "$d/.claude/parallel/overseer-inbox.cursor"
  out="$(ov_hs "$d" overseer-claim)"
  assert_match "$out" '.claude/handoffs/note.md'
  assert_match "$out" 'line two'
  assert_match "$out" 'line three'
  assert_no_match "$out" 'line one'
  [ ! -e "$d/.claude/parallel/overseer-handoff.pending" ] || fail "claim left the marker behind"
  [ "$(tail -n 1 "$d/.claude/parallel/overseer-inbox.md" | grep -c 'overseer took over$')" -eq 1 ] || fail "claim did not append the took-over line"
  [ "$(wc -l < "$d/.claude/parallel/overseer-inbox.md" | tr -d ' ')" -eq 4 ] || fail "claim appended other than one line"
  ok

  CASE="overseer-mark: an empty name marks without one, and the hook stays silent for any title"
  d="$(ov_dir noname)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md >/dev/null
  assert_match "$(cat "$d/.claude/parallel/overseer-handoff.pending")" '"name": ""'
  assert_empty "$(ov_hook "$d" '{"source":"startup","session_title":"anything"}')"

  CASE="overseer-mark: --name overrides pipeline.loop.overseer"
  d="$(ov_dir named orch-overseer)"
  ov_hs "$d" overseer-mark --note .claude/handoffs/note.md --name other-name >/dev/null
  assert_match "$(cat "$d/.claude/parallel/overseer-handoff.pending")" '"name": "other-name"'

  CASE="handoff-state: no subcommand still writes HANDOFF.md and leaves no overseer marker"
  d="$(ov_dir plainmode orch-overseer)"
  ov_hs "$d" >/dev/null
  [ -f "$d/.claude/HANDOFF.md" ] || fail "HANDOFF.md was not written"
  [ ! -e "$d/.claude/parallel/overseer-handoff.pending" ] || fail "plain mode wrote an overseer marker"
  ok
fi

# ── close-tasks.sh: trailer-only tag matching, `_manual_` exemptions, the
#    phase-aware reconcile refinement, and board's `manual` field (this
#    script's FIRST CI coverage) ────────────────────────────────────────────

ct_dir() {
  local d="$ROOT_TMP/ct-$1"
  mkdir -p "$d/.claude/pipeline" "$d/plans"
  printf '%s' "$d"
}

# Fixture rows contain literal em dashes (U+2014) -- write via printf so the
# bytes land as UTF-8 regardless of the host's default encoding.
run_ct() {
  local proj="$1"; shift
  set +e
  CT_OUT="$(cd "$proj" && bash "$CLOSE_TASKS" "$@" 2>&1)"
  CT_RC=$?
  set -e
  CT_OUT="$(printf '%s' "$CT_OUT" | tr -d '\r')"
}

CASE="close-tasks board: trailer-only matching -- a title merely mentioning a tag is not tagged"
d="$(ct_dir 01)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Row mentioning _manual_ in prose, not tagged \xe2\x80\x94 plans/a.md\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Row with a real manual tag \xe2\x80\x94 plans/a.md _manual_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Row mentioning pr_followup_of in prose, not tagged \xe2\x80\x94 plans/a.md\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Row with a real followup tag \xe2\x80\x94 plans/a.md _followup_\n' >> "$d/TASKS.md"
run_ct "$d" board --file TASKS.md
assert_rc "$CT_RC" 0
BOARD01="$d/board.json"
printf '%s' "$CT_OUT" > "$BOARD01"
set +e
PY_OUT="$(bash "$PLUGIN_ROOT/scripts/py.sh" - "$BOARD01" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
tasks = d['tasks']
assert tasks[0]['manual'] is False, "prose mention of _manual_ must not set manual=true"
assert '_manual_' in tasks[0]['title'], "prose mention of _manual_ must survive in title"
assert tasks[1]['manual'] is True, "a real trailing _manual_ tag must set manual=true"
assert '_manual_' not in tasks[1]['title'], "a real _manual_ tag must be stripped from title"
assert tasks[2]['followup'] is False, "prose mention (pr_followup_of) must not set followup=true"
assert 'pr_followup_of' in tasks[2]['title'], "pr_followup_of must survive stripping intact"
assert tasks[3]['followup'] is True, "a real trailing _followup_ tag must set followup=true"
assert '_followup_' not in tasks[3]['title'], "a real _followup_ tag must be stripped from title"
print("OK")
PYEOF
)"
PY_RC=$?
set -e
[ "$PY_RC" -eq 0 ] || fail "board trailer-only assertions failed: $PY_OUT"
ok

CASE="close-tasks reconcile: exempts _manual_ and _followup_, still catches a forgotten row"
d="$(ct_dir 02)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Deliberately open manual row \xe2\x80\x94 plans/b.md _manual_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Deliberately open followup row \xe2\x80\x94 plans/b.md _followup_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Forgotten close-out row \xe2\x80\x94 plans/b.md\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/plan-b"
cat > "$d/.claude/pipeline/plan-b/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "plan-b", "plan_file": "plans/b.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"terminal_envelope_open_rows"'
assert_match "$CT_OUT" 'Forgotten close-out row'
assert_no_match "$CT_OUT" 'Deliberately open manual row'
assert_no_match "$CT_OUT" 'Deliberately open followup row'

CASE="close-tasks reconcile: phase-aware -- silent on a parked later phase, fires on the taken one"
d="$(ct_dir 03)"
printf '#### Phase 1 -- foo\n\nbody\n\n#### Phase 2 -- bar\n\nbody\n' > "$d/plans/c.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Phase 2 work not yet due \xe2\x80\x94 plans/c.md _plan: c_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Phase 1 work somehow still open \xe2\x80\x94 plans/c.md _plan: c_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/plan-c"
cat > "$d/.claude/pipeline/plan-c/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "plan-c", "plan_file": "plans/c.md", "status": "complete",
 "data": {"scope_gate": {"taken_phases": [1]}}}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'Phase 1 work somehow still open'
assert_no_match "$CT_OUT" 'Phase 2 work not yet due'

CASE="close-tasks reconcile: phase_tag_without_heading fires on an OPEN row, not on a CLOSED [x] row"
d="$(ct_dir 04)"
printf '#### Phase 1 -- foo\n\nbody\n' > "$d/plans/e.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Open row tagged with a phase the plan never declares \xe2\x80\x94 plans/e.md _plan: e_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
printf '\n## Done\n' >> "$d/TASKS.md"
printf -- '- [x] (P1) Closed row tagged with a phase the plan never declares \xe2\x80\x94 plans/e.md _plan: e_ \xc2\xb7 _phase: 3_ _completed_at: 2026-01-01T00:00:00Z_\n' >> "$d/TASKS.md"
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"phase_tag_without_heading"'
assert_match "$CT_OUT" 'Open row tagged with a phase the plan never declares'
assert_no_match "$CT_OUT" 'Closed row tagged with a phase the plan never declares'

CASE="close-tasks rows: first run (no envelope on disk) still reports tagged rows"
d="$(ct_dir 05)"
# No run.json anywhere under .claude/pipeline -- this is the exact incident
# shape: `reconcile | grep <slug>` only sees EXISTING envelopes, so a first
# run for a plan always reads zero rows even though tagged rows are open.
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Open row, no work started yet \xe2\x80\x94 plans/rowplan.md _plan: rowplan_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [~] (P1) In-progress row this run is taking \xe2\x80\x94 plans/rowplan.md _plan: rowplan_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Followup-tagged row, deliberately open \xe2\x80\x94 plans/rowplan.md _plan: rowplan_ \xc2\xb7 _phase: 2_ _followup_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Manual-only row \xe2\x80\x94 plans/rowplan.md _plan: rowplan_ \xc2\xb7 _phase: 2_ _manual_\n' >> "$d/TASKS.md"
printf '\n## Done\n' >> "$d/TASKS.md"
printf -- '- [x] (P1) Already-closed row from an earlier phase \xe2\x80\x94 plans/rowplan.md _plan: rowplan_ \xc2\xb7 _phase: 1_ _completed_at: 2026-01-01_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) A different plan entirely, must be excluded \xe2\x80\x94 plans/otherplan.md _plan: otherplan_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" rows --plan rowplan --plan-file plans/rowplan.md
assert_rc "$CT_RC" 0
ROWS05="$d/rows.json"
printf '%s' "$CT_OUT" > "$ROWS05"
set +e
PY_OUT="$(bash "$PLUGIN_ROOT/scripts/py.sh" - "$ROWS05" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d['match_key'] == 'rowplan', d
m = d['matched']
by_line = {r['line']: r for r in m}
assert len(m) == 5, f"expected 5 rowplan rows (first run, zero envelopes), got {len(m)}: {m}"
assert not any('otherplan' in r['text'] for r in m), "a row tagged for a DIFFERENT plan must be excluded"
open_row = next(r for r in m if 'Open row, no work started yet' in r['text'])
assert open_row['state'] == 'open' and open_row['phase'] == 1
assert open_row['followup'] is False and open_row['manual'] is False
inprog_row = next(r for r in m if 'In-progress row this run is taking' in r['text'])
assert inprog_row['state'] == 'in_progress' and inprog_row['phase'] == 1
followup_row = next(r for r in m if 'Followup-tagged row' in r['text'])
assert followup_row['state'] == 'open' and followup_row['phase'] == 2
assert followup_row['followup'] is True and followup_row['manual'] is False
manual_row = next(r for r in m if 'Manual-only row' in r['text'])
assert manual_row['state'] == 'open' and manual_row['phase'] == 2
assert manual_row['manual'] is True and manual_row['followup'] is False
done_row = next(r for r in m if 'Already-closed row' in r['text'])
assert done_row['state'] == 'done' and done_row['phase'] == 1
print("OK")
PYEOF
)"
PY_RC=$?
set -e
[ "$PY_RC" -eq 0 ] || fail "rows assertions failed: $PY_OUT"
ok

CASE="close-tasks reconcile: --json is accepted as a documented no-op (output is always JSON)"
d="$(ct_dir 06)"
printf '## Active / Pending\n' > "$d/TASKS.md"
run_ct "$d" reconcile --file TASKS.md --json
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"drift_count"'

CASE="close-tasks rows: raw plan-file basename (prefixed) and Stage 0's stripped slug both match rows tagged with the stripped slug"
d="$(ct_dir 07)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Row for add-orders \xe2\x80\x94 plans/brainstorm-add-orders.md _plan: add-orders_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Row for a different plan, must stay excluded \xe2\x80\x94 plans/other.md _plan: other_\n' >> "$d/TASKS.md"
run_ct "$d" rows --plan add-orders --plan-file plans/brainstorm-add-orders.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'Row for add-orders'
assert_no_match "$CT_OUT" 'Row for a different plan'
run_ct "$d" rows --plan brainstorm-add-orders --plan-file plans/brainstorm-add-orders.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'Row for add-orders'
assert_no_match "$CT_OUT" 'Row for a different plan'

CASE="close-tasks close --scope plan: raw plan-file basename (unstripped --key) closes the same [~] row the stripped slug would"
d="$(ct_dir 08)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) In-progress row for add-orders \xe2\x80\x94 plans/brainstorm-add-orders.md _plan: add-orders_\n' >> "$d/TASKS.md"
run_ct "$d" close --file TASKS.md --scope plan --key brainstorm-add-orders --plan-file plans/brainstorm-add-orders.md --dry-run
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'In-progress row for add-orders'
assert_no_match "$CT_OUT" '"closed": \[\]'

CASE="close-tasks reconcile --apply: terminal envelope closes only the [~] row, leaves the [ ] row reported but untouched"
d="$(ct_dir 09)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) In-progress row taken this run \xe2\x80\x94 plans/d.md _plan: d_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Parked row the scope gate never started \xe2\x80\x94 plans/d.md _plan: d_\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/plan-d"
cat > "$d/.claude/pipeline/plan-d/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "plan-d", "plan_file": "plans/d.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md --apply
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'Parked row the scope gate never started'
assert_match "$CT_OUT" '"closed 1 row(s) belonging to terminal envelope(s)"'
AFTER="$(cat "$d/TASKS.md")"
assert_match "$AFTER" '\[x\] (P1) In-progress row taken this run'
assert_match "$AFTER" '\[ \] (P1) Parked row the scope gate never started'

CASE="close-tasks reconcile: a row's _plan: tag wins over a substring hit on an unrelated envelope's slug"
d="$(ct_dir 10)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P2) Fix the enforce-model-cap.sh timeout \xe2\x80\x94 plans/brainstorm-hook-timeouts.md _plan: hook-timeouts_\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/model-cap"
cat > "$d/.claude/pipeline/model-cap/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "model-cap", "plan_file": "plans/model-cap.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"drift_count": 0'
assert_no_match "$CT_OUT" 'enforce-model-cap.sh timeout'
run_ct "$d" reconcile --file TASKS.md --apply
assert_rc "$CT_RC" 0
assert_no_match "$CT_OUT" 'enforce-model-cap.sh timeout'
AFTER="$(cat "$d/TASKS.md")"
assert_match "$AFTER" '\[~\] (P2) Fix the enforce-model-cap.sh timeout'

CASE="close-tasks reconcile: the SAME row's own _plan: tag still joins its real envelope"
mkdir -p "$d/.claude/pipeline/hook-timeouts"
cat > "$d/.claude/pipeline/hook-timeouts/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "hook-timeouts", "plan_file": "plans/hook-timeouts.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"drift_count": 1'
assert_match "$CT_OUT" '"envelope": "hook-timeouts"'
assert_no_match "$CT_OUT" '"envelope": "model-cap"'
assert_match "$CT_OUT" 'enforce-model-cap.sh timeout'

CASE="close-tasks board: a row's started_at is not taken from an unrelated envelope that merely contains its slug as a substring"
d="$(ct_dir 11)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P2) Fix the enforce-model-cap.sh timeout \xe2\x80\x94 plans/brainstorm-hook-timeouts.md _plan: hook-timeouts_\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/model-cap"
cat > "$d/.claude/pipeline/model-cap/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "model-cap", "plan_file": "plans/model-cap.md", "status": "complete", "started_at": "2099-01-01T00:00:00Z"}
EOF
run_ct "$d" board --file TASKS.md
assert_rc "$CT_RC" 0
BOARD11="$d/board.json"
printf '%s' "$CT_OUT" > "$BOARD11"
set +e
PY_OUT="$(bash "$PLUGIN_ROOT/scripts/py.sh" - "$BOARD11" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
row = d['tasks'][0]
assert 'enforce-model-cap.sh' in row['title']
assert row['started_at'] is None, f"started_at must not be borrowed from the unrelated model-cap envelope: {row['started_at']!r}"
print("OK")
PYEOF
)"
PY_RC=$?
set -e
[ "$PY_RC" -eq 0 ] || fail "board started_at assertions failed: $PY_OUT"
ok

# ── close-tasks.sh: the legacy (untagged-row) fallback must require a
#    "specific" slug -- a single-word envelope slug (`cleanup`, `fix`, `task`)
#    is ordinary English and must never match an untagged row by prose alone;
#    only a path match or a hyphen-compound slug counts (tag matches, when a
#    row DOES carry a `_plan:` tag, are unaffected either way) ────────────────

CASE="close-tasks reconcile --apply: single-word envelope slug 'cleanup' must NOT match an untagged row that merely mentions the word"
d="$(ct_dir 12)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) Run the cleanup script \xe2\x80\x94 plans/other-feature.md\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/cleanup"
cat > "$d/.claude/pipeline/cleanup/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "cleanup", "plan_file": "plans/x.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"drift_count": 0'
assert_no_match "$CT_OUT" 'terminal_envelope_open_rows'
run_ct "$d" reconcile --file TASKS.md --apply
assert_rc "$CT_RC" 0
AFTER="$(cat "$d/TASKS.md")"
assert_match "$AFTER" '\[~\] (P1) Run the cleanup script'
assert_no_match "$AFTER" '## Done'

CASE="close-tasks reconcile: hyphen-compound envelope slug 'hook-timeouts' still matches an untagged row mentioning it (unaffected by the specificity gate)"
d="$(ct_dir 13)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) Fix hook-timeouts in enforce-model-cap \xe2\x80\x94 plans/other.md\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/pipeline/hook-timeouts"
cat > "$d/.claude/pipeline/hook-timeouts/run.json" <<'EOF'
{"schema_version": 1, "feature_slug": "hook-timeouts", "plan_file": "plans/hook-timeouts.md", "status": "complete"}
EOF
run_ct "$d" reconcile --file TASKS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"drift_count": 1'
assert_match "$CT_OUT" '"envelope": "hook-timeouts"'
assert_match "$CT_OUT" 'Fix hook-timeouts in enforce-model-cap'

# ── close-tasks.sh waves: now/next grouping by lane, phase order, explicit tag
#    overrides, file-conflict inference, `_manual_` / unknown-file reporting,
#    the other-worktree overlap warning, and --write ─────────────────────────

# Reads a python body on stdin with `d` bound to the parsed `waves` JSON from
# $CT_OUT; the body asserts, this helper reports.
waves_check() {
  local f="$ROOT_TMP/waves-out-$$.json" out rc
  printf '%s' "$CT_OUT" > "$f"
  set +e
  out="$({ printf 'import json, sys\nd = json.load(open(sys.argv[1], encoding="utf-8"))\n'; cat; printf 'print("OK")\n'; } \
    | bash "$PLUGIN_ROOT/scripts/py.sh" - "$f" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail "waves assertions failed: $out :: $CT_OUT"
}

# One plan file with two phases, each naming its files on a step-level line.
wv_plan() {
  printf '### Implementation Steps\n#### Phase 1 \xe2\x80\x94 one\n1. step\n   Files: `%s`\n#### Phase 2 \xe2\x80\x94 two\n2. step\n   Files: `%s`\n' "$2" "$3" > "$1"
}

CASE="close-tasks waves: a later phase waits on an earlier undone phase of the same plan; lane comes from the files"
d="$(ct_dir w01)"
wv_plan "$d/plans/p.md" src/a.py src/b.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Phase two \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Phase one \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['schema'] == 1
assert list(d['now']) == ['backend'], d['now']
assert d['now']['backend']['phase'] == 1, d['now']
assert [r['phase'] for r in d['next']['backend']] == [2], d['next']
assert d['needs_you'] == [] and d['unknown_files'] == [] and d['overlaps'] == []
PYEOF
ok

CASE="close-tasks waves: a blocked earlier phase still holds the later phase back (and an empty now-wave is {})"
d="$(ct_dir w02)"
wv_plan "$d/plans/p.md" src/a.py src/b.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Phase two \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n\n## Blocked\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Phase one \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_ _blocked_reason: waiting_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['now'] == {}, d['now']
assert d['next'] == {}, d['next']
PYEOF
ok

CASE="close-tasks waves: _after: replaces phase inference; a satisfied reference frees the row, an open one holds it"
d="$(ct_dir w03)"
wv_plan "$d/plans/p.md" src/a.py src/b.py
printf '### Implementation Steps\n#### Phase 1 \xe2\x80\x94 one\n1. step\n   Files: `docs/r.md`\n' > "$d/plans/r.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P2) P phase one \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) P phase two, freed \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_ \xc2\xb7 _after: gone_ \xc2\xb7 _lane: other_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) R held \xe2\x80\x94 plans/r.md _plan: r_ \xc2\xb7 _phase: 1_ \xc2\xb7 _after: p:1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert sorted(d['now']) == ['backend', 'other'], d['now']
assert d['now']['other']['title'].startswith('P phase two'), d['now']
held = [r['title'] for rs in d['next'].values() for r in rs]
assert held == ['R held'], d['next']
PYEOF
ok

CASE="close-tasks waves: two rows whose plan phases name the same file conflict; only one reaches now"
d="$(ct_dir w04)"
wv_plan "$d/plans/p.md" src/shared.py src/x.py
wv_plan "$d/plans/q.md" src/shared.py src/y.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) P one \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: l1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Q one \xe2\x80\x94 plans/q.md _plan: q_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: l2_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert list(d['now']) == ['l1'], d['now']
assert [r['title'] for r in d['next']['l2']] == ['Q one'], d['next']
assert [(c['source'], c['files']) for c in d['conflicts']] == [('inferred', ['src/shared.py'])], d['conflicts']
PYEOF
ok

CASE="close-tasks waves: an explicit _conflicts: keeps two file-disjoint rows out of the same wave"
d="$(ct_dir w05)"
wv_plan "$d/plans/p.md" src/a.py src/x.py
wv_plan "$d/plans/q.md" src/b.py src/y.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) P one \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: l1_ \xc2\xb7 _conflicts: q:1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Q one \xe2\x80\x94 plans/q.md _plan: q_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: l2_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert list(d['now']) == ['l1'] and 'l2' in d['next'], (d['now'], d['next'])
assert [c['source'] for c in d['conflicts']] == ['explicit'], d['conflicts']
PYEOF
ok

# Rows for plans p/q/r (phase 1, one lane each) that all name $3 in their phase-1 file list.
wv_hub_fixture() {
  local d="$1" f="$2" n
  printf '## Active / Pending\n' > "$d/TASKS.md"
  for n in "${@:3}"; do
    wv_plan "$d/plans/$n.md" "$f" "src/$n-2.py"
    printf -- '- [ ] (P1) %s one \xe2\x80\x94 plans/%s.md _plan: %s_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: l-%s_\n' "$n" "$n" "$n" "$n" >> "$d/TASKS.md"
  done
}

CASE="close-tasks waves: a file named by three plans is a hub -- no inferred conflict, listed in hub_files"
d="$(ct_dir w-hub1)"
wv_hub_fixture "$d" .claude-plugin/plugin.json r p q
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['conflicts'] == [], d['conflicts']
assert d['hub_files'] == [{'file': '.claude-plugin/plugin.json', 'plans': ['p', 'q', 'r']}], d['hub_files']
assert d['summary']['hub_files'] == 1 and d['summary']['conflicts'] == 0, d['summary']
assert sorted(d['now']) == ['l-p', 'l-q', 'l-r'], d['now']
PYEOF
ok

CASE="close-tasks waves: a file named by only two plans still conflicts and is not a hub"
d="$(ct_dir w-hub2)"
wv_hub_fixture "$d" .claude-plugin/plugin.json p q
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [(c['source'], c['files']) for c in d['conflicts']] == [('inferred', ['.claude-plugin/plugin.json'])], d['conflicts']
assert d['hub_files'] == [] and d['summary']['hub_files'] == 0, d['hub_files']
PYEOF
ok

CASE="close-tasks waves: hub_threshold from project.json is honoured; an invalid value falls back to 3"
d="$(ct_dir w-hub3)"
wv_hub_fixture "$d" src/shared.py p q
mkdir -p "$d/.claude"
printf '{"pipeline":{"action_items":{"hub_threshold":2}}}' > "$d/.claude/project.json"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['conflicts'] == [] and [h['file'] for h in d['hub_files']] == ['src/shared.py'], (d['conflicts'], d['hub_files'])
PYEOF
printf '{"pipeline":{"action_items":{"hub_threshold":1}}}' > "$d/.claude/project.json"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert len(d['conflicts']) == 1 and d['hub_files'] == [], (d['conflicts'], d['hub_files'])
PYEOF
ok

CASE="close-tasks waves: ignore_conflict_files globs drop a file from inferred conflicts without reporting a hub"
d="$(ct_dir w-hub4)"
wv_hub_fixture "$d" docs/CHANGELOG.md p q
mkdir -p "$d/.claude"
printf '{"pipeline":{"action_items":{"ignore_conflict_files":["docs/*.md"]}}}' > "$d/.claude/project.json"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['conflicts'] == [] and d['hub_files'] == [], (d['conflicts'], d['hub_files'])
PYEOF
ok

CASE="close-tasks waves: an explicit _conflicts: still conflicts on a hub file"
d="$(ct_dir w-hub5)"
wv_hub_fixture "$d" .claude-plugin/plugin.json p q r
perl -pi -e 's/_lane: l-p_/_lane: l-p_ \xc2\xb7 _conflicts: q:1_/' "$d/TASKS.md"  # not sed -i: BSD sed takes the next arg as a backup suffix
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [c['source'] for c in d['conflicts']] == ['explicit'], d['conflicts']
assert [h['file'] for h in d['hub_files']] == ['.claude-plugin/plugin.json'], d['hub_files']
PYEOF
ok

CASE="close-tasks waves: one row per lane (priority, then [~], decides); --write renders ACTION_ITEMS.md"
d="$(ct_dir w06)"
wv_plan "$d/plans/p.md" src/a.py src/x.py
wv_plan "$d/plans/q.md" src/b.py src/y.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Backend P1 \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [~] (P3) Backend in flight \xe2\x80\x94 plans/q.md _plan: q_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['now']['backend']['title'] == 'Backend in flight', d['now']
assert [r['title'] for r in d['next']['backend']] == ['Backend P1'], d['next']
assert d['written'] == 'ACTION_ITEMS.md'
PYEOF
[ -f "$d/ACTION_ITEMS.md" ] || fail "waves --write did not create ACTION_ITEMS.md"
assert_match "$(cat "$d/ACTION_ITEMS.md")" 'generated'
assert_match "$(cat "$d/ACTION_ITEMS.md")" '^## Now'
assert_match "$(cat "$d/ACTION_ITEMS.md")" '^### backend'
ok

CASE="close-tasks waves: --write creates a missing file with the banner and regenerates a bannered one"
d="$(ct_dir w06b)"
printf '## Active / Pending\n- [ ] (P1) Solo row\n' > "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
[ -f "$d/ACTION_ITEMS.md" ] || fail "waves --write did not create a missing ACTION_ITEMS.md"
BANNER="$(printf '<!-- generated \xe2\x80\x94 edit TASKS.md')"
assert_match "$(head -n 1 "$d/ACTION_ITEMS.md")" "^$BANNER"
printf '%s\nstale\n' "$BANNER" > "$d/ACTION_ITEMS.md"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
assert_match "$(cat "$d/ACTION_ITEMS.md")" 'Solo row'
ok

CASE="close-tasks waves: --write never overwrites a hand-written file (plain, BOM+CRLF); JSON carries write_skipped, exit 0"
d="$(ct_dir w06c)"
printf '## Active / Pending\n- [ ] (P1) Solo row\n' > "$d/TASKS.md"
printf '# My priorities\nhand written\n' > "$d/ACTION_ITEMS.md"
cp "$d/ACTION_ITEMS.md" "$d/orig.md"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'left untouched'
CT_OUT="$(printf '%s
' "$CT_OUT" | sed -n '/^{/,$p')"
waves_check <<'PYEOF'
assert d['written'] is None, d
assert 'not generated' in d['write_skipped'], d
PYEOF
cmp -s "$d/ACTION_ITEMS.md" "$d/orig.md" || fail "waves --write modified a hand-written ACTION_ITEMS.md"
printf '\xef\xbb\xbf# Curated\r\nline two\r\n' > "$d/ACTION_ITEMS.md"
cp "$d/ACTION_ITEMS.md" "$d/orig.md"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
CT_OUT="$(printf '%s
' "$CT_OUT" | sed -n '/^{/,$p')"
waves_check <<'PYEOF'
assert d['written'] is None and d['write_skipped'], d
PYEOF
cmp -s "$d/ACTION_ITEMS.md" "$d/orig.md" || fail "waves --write modified a BOM/CRLF hand-written file"
ok

CASE="close-tasks waves: _manual_ rows go to needs_you; a row with no resolvable files runs in parallel and is listed in unknown_files"
d="$(ct_dir w07)"
wv_plan "$d/plans/p.md" src/a.py src/x.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Human job \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_ \xc2\xb7 _manual_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Legacy row with no plan \xe2\x80\x94 just do it\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Backend row \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [r['title'] for r in d['needs_you']] == ['Human job'], d['needs_you']
assert [r['title'] for r in d['unknown_files']] == ['Legacy row with no plan — just do it'] or \
    [r['title'] for r in d['unknown_files']][0].startswith('Legacy row'), d['unknown_files']
assert sorted(d['now']) == ['backend', 'general'], d['now']
PYEOF
ok

CASE="close-tasks waves: a now row whose files are dirty in ANOTHER worktree gets overlaps; the current worktree and clean ones do not"
d="$(ct_dir w08)"
if (cd "$d" && git init -q) >/dev/null 2>&1; then
  mkdir -p "$d/src"
  printf 'x\n' > "$d/src/a.py"
  wv_plan "$d/plans/p.md" src/a.py src/x.py
  printf '## Active / Pending\n' > "$d/TASKS.md"
  printf -- '- [ ] (P1) Touches a \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
  (cd "$d" && git add -A && git -c user.name=t -c user.email=t@t commit -q -m init) >/dev/null 2>&1 || fail "waves overlap fixture: commit failed"
  # Dirt in the CURRENT worktree must not count.
  printf 'dirty-here\n' >> "$d/src/a.py"
  run_ct "$d" waves --file TASKS.md
  assert_rc "$CT_RC" 0
  waves_check <<'PYEOF'
assert d['overlaps'] == [] and 'overlaps' not in d['now']['backend'], d
PYEOF
  (cd "$d" && git checkout -q -- src/a.py && git worktree add -q -b other "$ROOT_TMP/ct-w08-other") >/dev/null 2>&1 || fail "waves overlap fixture: worktree add failed"
  printf 'dirty-there\n' >> "$ROOT_TMP/ct-w08-other/src/a.py"
  run_ct "$d" waves --file TASKS.md
  assert_rc "$CT_RC" 0
  waves_check <<'PYEOF'
ov = d['now']['backend']['overlaps']
assert len(ov) == 1 and ov[0]['branch'] == 'other' and ov[0]['files'] == ['src/a.py'], ov
assert len(d['overlaps']) == 1
PYEOF
  ok
else
  echo "[skip] waves overlap: git init unavailable"
fi

CASE="close-tasks waves: outside a git repo the overlap check is silent"
d="$(ct_dir w09)"
wv_plan "$d/plans/p.md" src/a.py src/x.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Row \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['overlaps'] == [] and list(d['now']) == ['backend'], d
PYEOF
ok

CASE="close-tasks board: exposes after/conflicts/lane from the trailer only"
d="$(ct_dir w10)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Prose mentions _lane: fake_ here \xe2\x80\x94 plans/p.md _after: p:1_ \xc2\xb7 _conflicts: q_ \xc2\xb7 _lane: ui_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Prose only mentions _after: z_ \xe2\x80\x94 plans/p.md\n' >> "$d/TASKS.md"
run_ct "$d" board --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
t = d['tasks']
assert t[0]['after'] == ['p:1'] and t[0]['conflicts'] == ['q'] and t[0]['lane'] == 'ui', t[0]
assert t[1]['after'] == [] and t[1]['lane'] is None, t[1]
PYEOF
ok

CASE="close-tasks board/waves: a title documenting tag syntax keeps its text; trailer tags are still stripped"
d="$(ct_dir w11)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P2) Row tags `_after:/_conflicts:/_lane:` parsed in close-tasks.sh \xe2\x80\x94 docs/plans/x.md _plan: x_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Plain title \xe2\x80\x94 docs/plans/y.md _plan: y_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" board --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
t = d['tasks']
assert t[0]['title'] == 'Row tags `_after:/_conflicts:/_lane:` parsed in close-tasks.sh', t[0]
assert t[1]['title'] == 'Plain title', t[1]
PYEOF
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
titles = [r['title'] for lane in d['now'].values() for r in [lane]] + [r['title'] for r in d['unknown_files']]
assert any('_after:/_conflicts:/_lane:' in t for t in titles), titles
PYEOF
ok

# ── close-tasks.sh tag: the only writer of _after:/_conflicts:/_lane: ────────

tag_fixture() {
  local d="$1"
  wv_plan "$d/plans/p.md" src/a.py src/b.py
  printf '## Active / Pending\n' > "$d/TASKS.md"
  printf -- '- [ ] (P1) Alpha work \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
  printf -- '- [~] (P2) Beta work \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
  printf -- '- [ ] Gamma bare title\n\n## Done\n' >> "$d/TASKS.md"
  printf -- '- [x] (P2) Delta finished \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
}

# Same shape as waves_check, bound to $CT_OUT.
tag_check() { waves_check; }

CASE="close-tasks tag: --add appends to the trailer in the chaining style, touches no checkbox; --remove undoes it byte-for-byte"
d="$(ct_dir t01)"
tag_fixture "$d"
cp "$d/TASKS.md" "$d/TASKS.orig"
run_ct "$d" tag --file TASKS.md --row Beta --add after:p:1
assert_rc "$CT_RC" 0
tag_check <<'PYEOF'
assert d['changed'] is True and d['tag'] == '_after: p:1_' and d['line'] == 3, d
PYEOF
grep -qF -- "$(printf -- '(P2) Beta work \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_ \xc2\xb7 _after: p:1_')" "$d/TASKS.md" || fail "tag add: row not extended in chaining style: $(cat "$d/TASKS.md")"
[ "$(grep -c '^- \[~\]' "$d/TASKS.md")" -eq 1 ] || fail "tag add: checkbox state changed"
run_ct "$d" tag --file TASKS.md --row Beta --remove after:p:1
assert_rc "$CT_RC" 0
cmp -s "$d/TASKS.md" "$d/TASKS.orig" || fail "tag remove did not restore the original bytes"
ok

CASE="close-tasks tag: re-adding an existing tag is idempotent; removing an absent tag is a no-op"
d="$(ct_dir t02)"
tag_fixture "$d"
run_ct "$d" tag --file TASKS.md --row Alpha --add lane:docs
assert_rc "$CT_RC" 0
cp "$d/TASKS.md" "$d/TASKS.once"
run_ct "$d" tag --file TASKS.md --row Alpha --add lane:docs
assert_rc "$CT_RC" 0
tag_check <<'PYEOF'
assert d['changed'] is False, d
PYEOF
cmp -s "$d/TASKS.md" "$d/TASKS.once" || fail "idempotent re-add rewrote the file"
run_ct "$d" tag --file TASKS.md --row Gamma --remove after:p:1
assert_rc "$CT_RC" 0
tag_check <<'PYEOF'
assert d['changed'] is False, d
PYEOF
cmp -s "$d/TASKS.md" "$d/TASKS.once" || fail "removing an absent tag rewrote the file"
ok

CASE="close-tasks tag: a row with no trailer gains one; refusals (grammar, unknown plan/phase, 0 or many matches, closed row) exit 1 and write nothing"
d="$(ct_dir t03)"
tag_fixture "$d"
run_ct "$d" tag --file TASKS.md --row Gamma --add lane:ops
assert_rc "$CT_RC" 0
grep -qF -- "$(printf -- '- [ ] Gamma bare title \xe2\x80\x94 _lane: ops_')" "$d/TASKS.md" || fail "tag add on a trailer-less row: $(cat "$d/TASKS.md")"
cp "$d/TASKS.md" "$d/TASKS.before"
for spec in \
  "bad_grammar|Alpha|--add|after:P:1" \
  "bad_grammar|Alpha|--add|lane:has_underscore" \
  "bad_grammar|Alpha|--add|nonsense:x" \
  "unknown_plan|Alpha|--add|after:nosuchplan" \
  "unknown_phase|Alpha|--add|after:p:9" \
  "no_match|zzznothing|--add|lane:x" \
  "no_match|Delta|--add|lane:x" \
  "ambiguous|work|--add|lane:x"; do
  IFS='|' read -r want needle mode val <<<"$spec"
  run_ct "$d" tag --file TASKS.md --row "$needle" "$mode" "$val"
  assert_rc "$CT_RC" 1
  assert_match "$CT_OUT" "\"code\": \"$want\""
done
cmp -s "$d/TASKS.md" "$d/TASKS.before" || fail "a refused tag call modified TASKS.md"
ok

CASE="close-tasks tag: CRLF TASKS.md keeps CRLF on every line and the em-dash bytes"
d="$(ct_dir t04)"
tag_fixture "$d"
awk '{ printf "%s\r\n", $0 }' "$d/TASKS.md" > "$d/TASKS.crlf" && mv "$d/TASKS.crlf" "$d/TASKS.md"  # BSD sed: no \r escape, no bare -i
run_ct "$d" tag --file TASKS.md --row Alpha --add after:p:2
assert_rc "$CT_RC" 0
total="$(wc -l < "$d/TASKS.md")"
crlf="$(grep -c $'\r$' "$d/TASKS.md")"
[ "$total" -eq "$crlf" ] || fail "CRLF not preserved ($crlf of $total lines)"
[ "$(grep -c $'\xe2\x80\x94' "$d/TASKS.md")" -ge 3 ] || fail "em-dash bytes lost"
grep -q '_after: p:2_' "$d/TASKS.md" || fail "tag not written in CRLF file"
ok

CASE="close-tasks waves: summary counts and a stable open_hash that moves when the open-row set does"
d="$(ct_dir t05)"
tag_fixture "$d"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
h1="$(printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; print(json.load(sys.stdin)["open_hash"])')"
waves_check <<'PYEOF'
s = d['summary']
assert set(s) == {'now', 'lanes', 'next', 'later', 'needs_you', 'unknown_files', 'conflicts', 'hub_files', 'bugs', 'bugs_hidden'}, s
assert s['now'] == len(d['now']) and s['next'] == sum(len(v) for v in d['next'].values()), (s, d)
assert s['needs_you'] == 0 and isinstance(d['open_hash'], str) and d['open_hash'], d
PYEOF
run_ct "$d" waves --file TASKS.md
h2="$(printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; print(json.load(sys.stdin)["open_hash"])')"
[ "$h1" = "$h2" ] || fail "open_hash is not stable across identical runs"
run_ct "$d" tag --file TASKS.md --row Gamma --add lane:ops
run_ct "$d" waves --file TASKS.md
h3="$(printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; print(json.load(sys.stdin)["open_hash"])')"
[ "$h1" != "$h3" ] || fail "open_hash did not change after the open-row set changed"
ok

CASE="close-tasks tag: a row under a non-open section (## Notes, ## Done (archive)) is refused, Notes as not_open_section and a Done heading as no_match; a second different _lane: is refused as lane_set"
d="$(ct_dir t06)"
tag_fixture "$d"
printf -- '\n## Notes\n- [ ] Parked note row\n\n## Done (archive)\n- [ ] Old archived row\n' >> "$d/TASKS.md"
run_ct "$d" tag --file TASKS.md --row "Parked note" --add lane:ops
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "not_open_section"'
run_ct "$d" tag --file TASKS.md --row "archived" --add lane:ops
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "no_match"'
run_ct "$d" tag --file TASKS.md --row Alpha --add lane:docs
assert_rc "$CT_RC" 0
cp "$d/TASKS.md" "$d/TASKS.before"
run_ct "$d" tag --file TASKS.md --row Alpha --add lane:ops
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "lane_set"'
cmp -s "$d/TASKS.md" "$d/TASKS.before" || fail "a lane_set refusal modified TASKS.md"
ok

CASE="close-tasks tag --evidence: short, absent or other-phase quotes are refused and write nothing; a 20+ char quote from the row's own phase is applied"
d="$(ct_dir t07)"
printf '### Implementation Steps\n#### Phase 1 \xe2\x80\x94 one\n1. step\n   Files: `src/a.py`\n   Alpha must finish before the api migration starts.\n#### Phase 2 \xe2\x80\x94 two\n2. step\n   Files: `src/b.py`\n   Beta reads the table that the migration creates.\n' > "$d/plans/p.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Alpha work \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Beta work \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
cp "$d/TASKS.md" "$d/TASKS.before"
for ev in "" "   " "Files: src/a" "this sentence is nowhere in the plan text" "Beta reads the table that the migration creates."; do
  run_ct "$d" tag --file TASKS.md --row Alpha --add after:p:2 --evidence "$ev"
  assert_rc "$CT_RC" 1
  assert_match "$CT_OUT" '"code": "bad_evidence"'
done
cmp -s "$d/TASKS.md" "$d/TASKS.before" || fail "a refused --evidence call modified TASKS.md"
run_ct "$d" tag --file TASKS.md --row Beta --add after:p:1 --evidence "  Beta reads the table that the migration creates.  "
assert_rc "$CT_RC" 0
grep -q '_after: p:1_' "$d/TASKS.md" || fail "valid evidence was not applied"
ok

CASE="close-tasks waves: a row two hops out (phase 3 behind an undone phase 2) lands in later and in the --write file"
d="$(ct_dir w11)"
printf '### Implementation Steps\n#### Phase 1 \xe2\x80\x94 a\n1. s\n   Files: `src/a.py`\n#### Phase 2 \xe2\x80\x94 b\n2. s\n   Files: `src/b.py`\n#### Phase 3 \xe2\x80\x94 c\n3. s\n   Files: `src/c.py`\n' > "$d/plans/p.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
for n in 1 2 3; do
  printf -- '- [ ] (P1) Phase %s row \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: %s_\n' "$n" "$n" >> "$d/TASKS.md"
done
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [r['title'] for r in d['later']] == ['Phase 3 row'] and d['later'][0]['why'] == 'waiting-on', d['later']
assert d['summary']['later'] == 1, d['summary']
PYEOF
assert_match "$(cat "$d/ACTION_ITEMS.md")" '^## Later (1)$'
assert_match "$(cat "$d/ACTION_ITEMS.md")" 'Phase 3 row'
ok

CASE="close-tasks waves: an _after: cycle puts both rows in later with why cycle"
d="$(ct_dir w12)"
wv_plan "$d/plans/c.md" src/a.py src/b.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Cycle X \xe2\x80\x94 plans/c.md _plan: c_ \xc2\xb7 _phase: 1_ \xc2\xb7 _after: c:2_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Cycle Y \xe2\x80\x94 plans/c.md _plan: c_ \xc2\xb7 _phase: 2_ \xc2\xb7 _after: c:1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['now'] == {} and d['next'] == {}, d
assert sorted(r['title'] for r in d['later']) == ['Cycle X', 'Cycle Y'], d['later']
assert all(r['why'] == 'cycle' for r in d['later']), d['later']
PYEOF
ok

CASE="close-tasks waves: a row behind a Blocked row is later (blocked-by)"
d="$(ct_dir w13)"
wv_plan "$d/plans/b.md" src/a.py src/b.py
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Second \xe2\x80\x94 plans/b.md _plan: b_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
printf -- '\n## Blocked\n- [ ] (P1) First \xe2\x80\x94 plans/b.md _plan: b_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [(r['title'], r['why']) for r in d['later']] == [('Second', 'blocked-by')], d['later']
PYEOF
ok

CASE="close-tasks waves: bare 'e.g.' / 'etc.' prose on a Files: line makes no pseudo-file, so two plans do not conflict"
d="$(ct_dir w14)"
for n in x y; do
  printf '### Implementation Steps\n#### Phase 1 \xe2\x80\x94 one\n1. step\n   Files: e.g. etc. i.e. whatever\n' > "$d/plans/$n.md"
done
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Plan x \xe2\x80\x94 plans/x.md _plan: x_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: one_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P1) Plan y \xe2\x80\x94 plans/y.md _plan: y_ \xc2\xb7 _phase: 1_ \xc2\xb7 _lane: two_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['conflicts'] == [] and sorted(d['now']) == ['one', 'two'], d
PYEOF
ok

CASE="close-tasks waves: a TASKS.md in a subdirectory still sees overlap with another worktree (root-relative paths)"
d="$(ct_dir w15)"
if (cd "$d" && git init -q) >/dev/null 2>&1; then
  mkdir -p "$d/sub/plans" "$d/sub/src"
  printf 'x\n' > "$d/sub/src/a.py"
  wv_plan "$d/sub/plans/p.md" src/a.py src/x.py
  printf '## Active / Pending\n' > "$d/sub/TASKS.md"
  printf -- '- [ ] (P1) Touches a \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/sub/TASKS.md"
  (cd "$d" && git add -A && git -c user.name=t -c user.email=t@t commit -q -m init) >/dev/null 2>&1 || fail "nested overlap fixture: commit failed"
  (cd "$d" && git worktree add -q -b other2 "$ROOT_TMP/ct-w15-other") >/dev/null 2>&1 || fail "nested overlap fixture: worktree add failed"
  printf 'dirty-there\n' >> "$ROOT_TMP/ct-w15-other/sub/src/a.py"
  run_ct "$d/sub" waves --file TASKS.md
  assert_rc "$CT_RC" 0
  waves_check <<'PYEOF'
ov = d['now']['backend']['overlaps']
assert len(ov) == 1 and ov[0]['files'] == ['sub/src/a.py'], ov
PYEOF
  ok
else
  echo "[skip] nested waves overlap: git init unavailable"
fi

# ── close-tasks.sh waves --gate: the enable rule as one command ─────────────
gate_check() { # $1 = expected enabled (True|False), $2 = expected basename of file
  local f="$ROOT_TMP/gate-out-$$.json" out rc
  printf '%s' "$CT_OUT" > "$f"
  set +e
  out="$(bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys,os
d=json.load(open(sys.argv[1],encoding="utf-8"))
assert str(d["enabled"])==sys.argv[2],d
assert os.path.basename(d["file"])==sys.argv[3] and d["reason"],d
print("OK")' "$f" "$1" "$2" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail "gate assertions failed: $out :: $CT_OUT"
}
gate_dir() { # $1 = id, $2 = project.json body or empty
  local g; g="$(ct_dir "$1")"
  printf '## Active / Pending\n- [ ] (P1) Solo row\n' > "$g/TASKS.md"
  mkdir -p "$g/.claude"
  [ -n "$2" ] && printf '%s' "$2" > "$g/.claude/project.json"
  printf '%s' "$g"
}

CASE="close-tasks waves --gate: enabled:false vetoes even a generated file"
d="$(gate_dir g01 '{"pipeline":{"action_items":{"enabled":false}}}')"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
run_ct "$d" waves --file TASKS.md --gate
assert_rc "$CT_RC" 0
gate_check False ACTION_ITEMS.md
ok

CASE="close-tasks waves --gate: unset key + hand-written file is off"
d="$(gate_dir g02 '{}')"
printf '# mine\n' > "$d/ACTION_ITEMS.md"
run_ct "$d" waves --file TASKS.md --gate
gate_check False ACTION_ITEMS.md
ok

CASE="close-tasks waves --gate: unset key + generated file is on"
d="$(gate_dir g03 '')"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
run_ct "$d" waves --file TASKS.md --gate
gate_check True ACTION_ITEMS.md
ok

CASE="close-tasks waves --gate: enabled:true is on with no file"
d="$(gate_dir g04 '{"pipeline":{"action_items":{"enabled":true}}}')"
run_ct "$d" waves --file TASKS.md --gate
gate_check True ACTION_ITEMS.md
ok

CASE="close-tasks waves --gate: a custom file is honoured and the default name is ignored"
d="$(gate_dir g05 '{"pipeline":{"action_items":{"file":"ACTION_WAVES.md"}}}')"
run_ct "$d" waves --file TASKS.md --write ACTION_ITEMS.md
run_ct "$d" waves --file TASKS.md --gate
gate_check False ACTION_WAVES.md
run_ct "$d" waves --file TASKS.md --write ACTION_WAVES.md
run_ct "$d" waves --file TASKS.md --gate
gate_check True ACTION_WAVES.md
ok

# ── close-tasks.sh close --in-place ─────────────────────────────────────────
CASE="close-tasks close --in-place: row stays on its line as [x], moved[] empty; default still moves"
d="$(ct_dir ip1)"
printf '## Active / Pending\n- [~] (P1) Alpha \xe2\x80\x94 plans/a.md _plan: a_\n- [ ] (P2) Beta\n\n## Done\n' > "$d/TASKS.md"
printf 'plans/a.md\n' > "$d/ids.txt"
cp "$d/TASKS.md" "$d/orig.md"
run_ct "$d" close --file TASKS.md --scope resolved --ids-file ids.txt --in-place
assert_rc "$CT_RC" 0
f="$ROOT_TMP/ip-out-$$.json"; printf '%s' "$CT_OUT" > "$f"
bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
assert d["moved"]==[] and len(d["closed"])==1,d
L=open(sys.argv[2],encoding="utf-8").read().split("\n")
assert L[1].startswith("- [x] (P1) Alpha") and "_completed_at:" in L[1],L
assert L[2].startswith("- [ ] (P2) Beta"),L
assert L.index("## Done")==4 and not any("Alpha" in l for l in L[5:]),L' "$f" "$d/TASKS.md" || fail "close --in-place assertions failed: $CT_OUT"
cp "$d/orig.md" "$d/TASKS.md"
run_ct "$d" close --file TASKS.md --scope resolved --ids-file ids.txt
assert_rc "$CT_RC" 0
printf '%s' "$CT_OUT" > "$f"
bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
assert len(d["moved"])==1,d
L=open(sys.argv[2],encoding="utf-8").read().split("\n")
assert "Alpha" in "\n".join(L[L.index("## Done"):]) and "Alpha" not in L[1],L' "$f" "$d/TASKS.md" || fail "default close no longer moves the row"
ok



# ── plan-refs.sh: added-line scan for plan/task references in code ─────────

PLAN_REFS="$PLUGIN_ROOT/scripts/plan-refs.sh"

pr_repo() {
  local d="$ROOT_TMP/pr-$1"
  mkdir -p "$d/src" "$d/plans"
  (cd "$d" && git init -q . && git config user.email t@t && git config user.name t \
    && git config core.autocrlf false \
    && printf 'x = 1\n' > src/a.py && printf '# notes\n' > notes.md \
    && printf 'old = "plans/legacy.md"\n' > src/old.py \
    && git add -A && git commit -q -m base)
  printf '%s' "$d"
}

# pr_scan <dir> [extra args] -> PR_OUT; asserts exit 0.
pr_scan() {
  local proj="$1"; shift
  set +e
  PR_OUT="$(cd "$proj" && bash "$PLAN_REFS" scan --base HEAD "$@" 2>&1)"
  PR_RC=$?
  set -e
  PR_OUT="$(printf '%s' "$PR_OUT" | tr -d '\r')"
  assert_rc "$PR_RC" 0
}

# pr_check <expected-hit-count> <python-expr over d (parsed JSON)>
pr_check() {
  printf '%s' "$PR_OUT" > "$ROOT_TMP/pr.json"
  bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
assert len(d["hits"])==int(sys.argv[2]),d
assert eval(sys.argv[3]),d' "$ROOT_TMP/pr.json" "$1" "${2:-True}" || fail "plan-refs assertion failed: $PR_OUT"
}

CASE="plan-refs: a plan path in a .py comment is a hit"
d="$(pr_repo 01)"
printf '# see plans/my-feature.md for why\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 1 'd["hits"][0]["file"]=="src/a.py" and d["hits"][0]["pattern"]=="plan-path" and d["hits"][0]["line"]==2'
ok

CASE="plan-refs: TASKS.md:N inside a string literal is a hit"
d="$(pr_repo 02)"
printf 'ROWS = [("a", "TASKS.md:244")]\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 1 'd["hits"][0]["pattern"]=="tasks-row"'
ok

CASE="plan-refs: task-12 is a hit"
d="$(pr_repo 03)"
printf '# fixed under task-12\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 1 'd["hits"][0]["pattern"]=="task-id"'
ok

CASE="plan-refs: the run slug is a hit as a whole token only"
d="$(pr_repo 04)"
printf '# part of widget-sync\nwidget_sync_total = 3\n# widget-syncing is a different token\n' >> "$d/src/a.py"
pr_scan "$d" --slug widget-sync
pr_check 1 'd["hits"][0]["pattern"]=="slug" and d["hits"][0]["line"]==2'
ok

CASE="plan-refs: no hit in .md files, plans/, TASKS.md or .claude/"
d="$(pr_repo 05)"
printf 'see plans/x.md and task-3 and TASKS.md:9\n' >> "$d/notes.md"
printf 'see plans/x.md and task-3\n' > "$d/plans/p.md"
printf -- '- [ ] task-3 plans/x.md TASKS.md:9\n' > "$d/TASKS.md"
mkdir -p "$d/.claude" && printf 'task-3 plans/x.md\n' > "$d/.claude/note.json"
pr_scan "$d"
pr_check 0 'd["scanned_files"]==0'
ok

CASE="plan-refs: a pre-existing reference on an unchanged line is not a hit"
d="$(pr_repo 06)"
printf 'y = 2\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 0 'd["scanned_files"]==1'
ok

CASE="plan-refs: an untracked new file is scanned in full"
d="$(pr_repo 07)"
printf '# plan\n' > "$d/plans/brainstorm-widget-sync.md"
printf 'a = 1\n# brainstorm-widget-sync decided this\n' > "$d/src/new.py"
pr_scan "$d"
pr_check 1 'd["hits"][0]["file"]=="src/new.py" and d["hits"][0]["pattern"]=="brainstorm-name" and d["hits"][0]["line"]==2'
ok

CASE="plan-refs: CRLF content is handled and text carries no CR"
d="$(pr_repo 08)"
printf 'a = 1\r\n# phase 2 of the plan\r\n' > "$d/src/crlf.py"
printf 'z = 3\r\n# plans/q.md\r\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 2 'all("\r" not in h["text"] for h in d["hits"]) and {h["pattern"] for h in d["hits"]}=={"phase-of-plan","plan-path"}'
ok

CASE="plan-refs: an arbitrary brainstorm-* word is not a hit; an existing plan stem is, a missing one is not"
d="$(pr_repo 09)"
printf '# plan\n' > "$d/plans/team-brainstorm-real-thing.md"
printf 'x = "brainstorm-toolkit"\n# team-brainstorm-real-thing\n# brainstorm-no-such-plan\n' >> "$d/src/a.py"
pr_scan "$d"
pr_check 1 'd["hits"][0]["line"]==3 and d["hits"][0]["pattern"]=="brainstorm-name"'
ok

CASE="plan-refs: --exclude-file leaves out another session's modified and untracked files"
d="$(pr_repo 10)"
printf '# see plans''/mine.md\n' >> "$d/src/a.py"
printf '# see plans''/theirs.md\n' >> "$d/src/old.py"
printf '# see plans''/theirs.md\n' > "$d/src/theirs_new.py"
printf 'src/old.py\nsrc/theirs_new.py\n' > "$d/excl.txt"
pr_scan "$d" --exclude-file excl.txt
pr_check 1 'd["hits"][0]["file"]=="src/a.py" and d["scanned_files"]==1'
ok

CASE="plan-refs: --exclude-file with a UTF-8 BOM and CRLF still excludes its first path"
d="$(pr_repo 11)"
printf '# see plans''/mine.md\n' >> "$d/src/a.py"
printf '# see plans''/theirs.md\n' >> "$d/src/old.py"
printf '\xef\xbb\xbfsrc/old.py\r\n' > "$d/excl.txt"
pr_scan "$d" --exclude-file excl.txt
pr_check 1 'd["hits"][0]["file"]=="src/a.py" and d["scanned_files"]==1'
ok

# ── plan-cites.sh: citation check for a plan draft ───────────────────────

PLAN_CITES="$PLUGIN_ROOT/scripts/plan-cites.sh"

pc_run() {
  local proj="$1"; shift
  set +e
  PC_OUT="$(cd "$proj" && bash "$PLAN_CITES" check "$@" 2>&1)"
  PC_RC=$?
  set -e
  PC_OUT="$(printf '%s' "$PC_OUT" | tr -d '\r')"
}

pc_check() {
  printf '%s' "$PC_OUT" > "$ROOT_TMP/pc.json"
  bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
assert eval(sys.argv[2]),d' "$ROOT_TMP/pc.json" "$1" || fail "plan-cites assertion failed: $PC_OUT"
}

pc_repo() {
  local d="$ROOT_TMP/pc-$1"
  mkdir -p "$d/src"
  printf 'a\nb\nc\n' > "$d/src/a.py"
  printf '# Decisions\n\n## 2026-11-15 merge queue writes refs\n' > "$d/DECISIONS.md"
  printf '%s' "$d"
}

CASE="plan-cites: existing paths and in-range lines are clean"
d="$(pc_repo 01)"
printf 'Reuse `src/a.py:2` and `src/a.py:1-3`; ruled in DECISIONS.md 2026-11-15.\n' > "$d/plan.md"
pc_run "$d" plan.md
assert_rc "$PC_RC" 0
pc_check 'd["checked"]==3 and not d["missing"] and not d["bad_line"] and not d["bad_decision"]'
ok

CASE="plan-cites: a missing path, an out-of-range line and an unknown decision date are reported"
d="$(pc_repo 02)"
printf 'See `src/b.py`.\nGuard at `src/a.py:9`.\nPer the decision log 2026-01-01.\n' > "$d/plan.md"
pc_run "$d" plan.md
assert_rc "$PC_RC" 0
pc_check 'd["missing"]==[{"ref":"src/b.py","plan_line":1}] and d["bad_line"][0]["lines"]==3 and d["bad_decision"]==[{"date":"2026-01-01","plan_line":3}]'
ok

CASE="plan-cites: placeholders, globs, URLs and unknown bare names are skipped"
d="$(pc_repo 03)"
printf '`<path>` `src/*.py` `https://x.y/z` `models.py:4` `--flag`\n' > "$d/plan.md"
pc_run "$d" plan.md
pc_check 'd["checked"]==0'
ok

CASE="plan-cites: no plan file is a usage error"
d="$(pc_repo 04)"
pc_run "$d" nope.md
assert_rc "$PC_RC" 2
ok

# ── migrate-project-json.sh: dead-key renames, value-preserving ──────────
MIGRATE="$PLUGIN_ROOT/scripts/migrate-project-json.sh"

# mj_run <dir> <check|apply> -> MJ_OUT (stdout JSON), MJ_RC
mj_run() {
  local proj="$1" sub="$2"
  set +e
  MJ_OUT="$(cd "$proj" && bash "$MIGRATE" "$sub" 2>"$ROOT_TMP/mj.err")"
  MJ_RC=$?
  set -e
  MJ_OUT="$(printf '%s' "$MJ_OUT" | tr -d '\r')"
}
# mj_py <dir> <python body over d (stdout JSON) and p (file path)>
mj_py() {
  printf '%s' "$MJ_OUT" > "$ROOT_TMP/mj.json"
  bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
p=sys.argv[2]+"/.claude/project.json"
assert eval(sys.argv[3]),d' "$ROOT_TMP/mj.json" "$1" "$2" || fail "migrate assertion failed: $MJ_OUT"
}
mj_dir() { mkdir -p "$ROOT_TMP/mj-$1/.claude"; printf '%s' "$ROOT_TMP/mj-$1"; }
mj_baks() { ls "$1/.claude" | grep -c 'project.json.bak-' || true; }

CASE="migrate-project-json: pipeline.* and models.focuses keys move to models.*/agents.*, other keys and order kept"
d="$(mj_dir 01)"
cat > "$d/.claude/project.json" <<'EOT2'
{
  "_comment": "keep me",
  "test": {"unit": "pytest"},
  "pipeline": {
    "sanity_check": {"model": "haiku", "focuses": ["a"]},
    "review_fix": {"enabled": true, "lenses": ["correctness"]},
    "decompose_min_tasks": 5
  },
  "models": {"implement": "sonnet", "focuses": ["a"]}
}
EOT2
mj_run "$d" apply
assert_rc "$MJ_RC" 0
printf '%s' "$MJ_OUT" > "$ROOT_TMP/mj.json"
bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
j=json.load(open(sys.argv[2]+"/.claude/project.json",encoding="utf-8"))
assert len(d["applied"])==5 and d["conflicts"]==[],d
assert j["models"]["sanity"]=="haiku" and j["agents"]["code_review_lenses"]==["correctness"] and j["agents"]["decompose_min_tasks"]==5,j
assert j["agents"]["sanity_focuses"]==["a"] and "focuses" not in j["models"],j
assert j["_comment"]=="keep me" and j["test"]=={"unit":"pytest"} and j["pipeline"]=={"review_fix":{"enabled":True}},j
assert list(j)[:3]==["_comment","test","pipeline"],list(j)' "$ROOT_TMP/mj.json" "$d" || fail "migrate result wrong: $MJ_OUT"
grep -q 'moved pipeline.sanity_check.model -> models.sanity' "$ROOT_TMP/mj.err" || fail "no stderr move line"
ok

CASE="migrate-project-json: a target holding a different value is a conflict -- both keys left, reported, no backup"
d="$(mj_dir 02)"
printf '{"pipeline":{"decompose_min_tasks":3},"agents":{"decompose_min_tasks":9}}\n' > "$d/.claude/project.json"
cp "$d/.claude/project.json" "$ROOT_TMP/mj02.orig"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
mj_py "$d" 'len(d["conflicts"])==1 and d["applied"]==[] and "backup" not in d'
cmp -s "$d/.claude/project.json" "$ROOT_TMP/mj02.orig" || fail "conflict file was modified"
[ "$(mj_baks "$d")" = "0" ] || fail "backup written for a no-op"
grep -q 'conflict: pipeline.decompose_min_tasks and agents.decompose_min_tasks' "$ROOT_TMP/mj.err" || fail "no stderr conflict line"
ok

CASE="migrate-project-json: a target path through a non-object value is a conflict -- the user's value is never replaced"
d="$(mj_dir 02b)"
printf '{"agents":null,"pipeline":{"decompose_min_tasks":3}}\n' > "$d/.claude/project.json"
cp "$d/.claude/project.json" "$ROOT_TMP/mj02b.orig"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
mj_py "$d" 'd["applied"]==[] and [c["blocked_by"] for c in d["conflicts"]]==["agents"]'
cmp -s "$d/.claude/project.json" "$ROOT_TMP/mj02b.orig" || fail "blocked file was modified"
ok

CASE="migrate-project-json: two old keys for one new key -- the second conflict names the key that filled it"
d="$(mj_dir 02c)"
printf '{"pipeline":{"sanity_check":{"focuses":["a"]}},"models":{"focuses":["b"]}}\n' > "$d/.claude/project.json"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
mj_py "$d" 'len(d["applied"])==1 and d["conflicts"][0]["new_set_by"]=="pipeline.sanity_check.focuses"'
ok

CASE="migrate-project-json: second apply is a no-op -- no new backup, file byte-identical"
d="$(mj_dir 03)"
printf '{"models":{"focuses":["x"]}}\n' > "$d/.claude/project.json"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
[ "$(mj_baks "$d")" = "1" ] || fail "first apply should leave one backup"
cp "$d/.claude/project.json" "$ROOT_TMP/mj03.after"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
mj_py "$d" 'd["applied"]==[] and d["moves"]==[]'
cmp -s "$d/.claude/project.json" "$ROOT_TMP/mj03.after" || fail "second apply changed the file"
[ "$(mj_baks "$d")" = "1" ] || fail "second apply wrote another backup"
ok

CASE="migrate-project-json: an old key whose target already holds an equal value is dropped; check is read-only"
d="$(mj_dir 04)"
printf '{"pipeline":{"decompose_min_tasks":4},"agents":{"decompose_min_tasks":4}}\n' > "$d/.claude/project.json"
cp "$d/.claude/project.json" "$ROOT_TMP/mj04.orig"
mj_run "$d" check
assert_rc "$MJ_RC" 0
mj_py "$d" 'len(d["moves"])==1 and d["conflicts"]==[]'
cmp -s "$d/.claude/project.json" "$ROOT_TMP/mj04.orig" || fail "check modified the file"
mj_run "$d" apply
mj_py "$d" 'json.load(open(p,encoding="utf-8"))=={"agents":{"decompose_min_tasks":4}}'
ok

CASE="migrate-project-json: CRLF line endings, 4-space indent and missing trailing newline survive"
d="$(mj_dir 05)"
printf '{\r\n    "pipeline": {\r\n        "decompose_min_tasks": 5\r\n    },\r\n    "x": "\xc3\xa9"\r\n}' > "$d/.claude/project.json"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import sys
b=open(sys.argv[1]+"/.claude/project.json","rb").read()
assert b.count(b"\r\n")==b.count(b"\n")>=4,b
assert b"\n    \"x\"" in b.replace(b"\r\n",b"\n") and not b.endswith(b"\n"),b
assert "é".encode("utf-8") in b,b' "$d" || fail "format not preserved"
ok

CASE="migrate-project-json: unknown keys are listed, comment keys skipped"
d="$(mj_dir 06)"
printf '{"_note":1,"//":"c","bogus":1,"models":{"implement":"sonnet","nope":2}}\n' > "$d/.claude/project.json"
mj_run "$d" check
assert_rc "$MJ_RC" 0
mj_py "$d" 'sorted(d["unknown"])==["bogus","models.nope"] and d["moves"]==[]'
ok

CASE="migrate-project-json: the toolkit template wins over a stale repo-local project.json.example"
d="$(mj_dir 09)"
printf '{"models":{"implement":"sonnet"}}
' > "$d/.claude/project.json"
printf '{"test":{}}
' > "$d/.claude/project.json.example"
mj_run "$d" check
assert_rc "$MJ_RC" 0
mj_py "$d" 'd["unknown"]==[] and d["example"].replace("\\","/").endswith("templates/project.json.example")'
ok

CASE="migrate-project-json: missing file is a no-op for check and apply"
d="$(mj_dir 07)"
mj_run "$d" apply
assert_rc "$MJ_RC" 0
mj_py "$d" 'd["exists"] is False and d["moves"]==[] and d["applied"]==[]'
[ ! -e "$d/.claude/project.json" ] || fail "missing file was created"
ok

CASE="migrate-project-json: malformed JSON exits 1 and leaves the file unchanged"
d="$(mj_dir 08)"
printf '{"pipeline": {oops' > "$d/.claude/project.json"
cp "$d/.claude/project.json" "$ROOT_TMP/mj08.orig"
mj_run "$d" apply
assert_rc "$MJ_RC" 1
cmp -s "$d/.claude/project.json" "$ROOT_TMP/mj08.orig" || fail "malformed file was modified"
[ "$(mj_baks "$d")" = "0" ] || fail "backup written for malformed file"
ok

CASE="migrate-project-json: bad usage exits 2"
set +e; bash "$MIGRATE" bogus >/dev/null 2>&1; rc=$?; set -e
assert_rc "$rc" 2
ok

# --- `_bug_` row flag ---------------------------------------------------------
bug_fixture() {
  printf '## Active / Pending\n' > "$1/TASKS.md"
  printf -- '- [ ] (P1) Plain one \xe2\x80\x94 plans/p.md _plan: p_\n' >> "$1/TASKS.md"
  printf -- '- [ ] (P2) Crash on save _bug_ \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _bug_\n' >> "$1/TASKS.md"
  printf -- '- [ ] (P3) Mentions _bug_ in prose only \xe2\x80\x94 plans/p.md _plan: q_\n' >> "$1/TASKS.md"
}

CASE="close-tasks rows/board --tag bug: only trailer-tagged bug rows; bug field set; title stripped of _bug_"
d="$(ct_dir bug1)"
bug_fixture "$d"
run_ct "$d" rows --plan p --file TASKS.md --tag bug
assert_rc "$CT_RC" 0
printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; d=json.load(sys.stdin); assert [m["line"] for m in d["matched"]]==[3] and d["matched"][0]["bug"] is True, d' || fail "rows --tag bug: $CT_OUT"
run_ct "$d" rows --file TASKS.md --tag bug
assert_rc "$CT_RC" 0
printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; d=json.load(sys.stdin); assert [m["line"] for m in d["matched"]]==[3], d' || fail "rows --tag bug without --plan: $CT_OUT"
run_ct "$d" board --file TASKS.md --tag bug
assert_rc "$CT_RC" 0
printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; d=json.load(sys.stdin); t=d["tasks"]; assert [x["line"] for x in t]==[3] and t[0]["bug"] is True, t; assert t[0]["title"]=="Crash on save _bug_", t' || fail "board --tag bug: $CT_OUT"
run_ct "$d" board --file TASKS.md
printf '%s' "$CT_OUT" | bash "$PLUGIN_ROOT/scripts/py.sh" -c 'import json,sys; d=json.load(sys.stdin); t=d["tasks"]; assert [x["bug"] for x in t]==[False,True,False], t' || fail "board bug field: $CT_OUT"
ok

CASE="close-tasks --tag: an unknown value is a usage error (exit 2)"
d="$(ct_dir bug2)"
bug_fixture "$d"
run_ct "$d" rows --plan p --file TASKS.md --tag nonsense
assert_rc "$CT_RC" 2
run_ct "$d" board --file TASKS.md --tag nonsense
assert_rc "$CT_RC" 2
ok

CASE="close-tasks tag: --add bug / --remove bug round trip restores the bytes; idempotent"
d="$(ct_dir bug3)"
printf '## Active / Pending\n- [ ] (P2) Alpha thing \xe2\x80\x94 plans/p.md _plan: p_\n- [ ] (P2) Beta thing\n' > "$d/TASKS.md"
cp "$d/TASKS.md" "$d/TASKS.orig"
run_ct "$d" tag --file TASKS.md --row Alpha --add bug
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"changed": true'
grep -q 'Alpha thing — plans/p.md _plan: p_ · _bug_$' "$d/TASKS.md" || fail "bug tag not appended to the trailer: $(cat "$d/TASKS.md")"
run_ct "$d" tag --file TASKS.md --row Alpha --add bug
assert_match "$CT_OUT" '"changed": false'
run_ct "$d" tag --file TASKS.md --row Beta --add bug
assert_rc "$CT_RC" 0
grep -q 'Beta thing — _bug_$' "$d/TASKS.md" || fail "bug tag not added to a row with no trailer"
run_ct "$d" tag --file TASKS.md --row Beta --remove bug
run_ct "$d" tag --file TASKS.md --row Alpha --remove bug
assert_rc "$CT_RC" 0
cmp -s "$d/TASKS.md" "$d/TASKS.orig" || fail "tag bug round trip did not restore the original bytes"
ok

CASE="close-tasks waves: bug rows sort first in a lane, summary.bugs counts them, the per-lane cap hides the rest"
d="$(ct_dir bug4)"
printf '## Active / Pending\n- [ ] (P1) Urgent plain\n' > "$d/TASKS.md"
for n in 1 2 3 4 5 6; do printf -- '- [ ] (P1) Bug %s \xe2\x80\x94 _bug_\n' "$n" >> "$d/TASKS.md"; done
run_ct "$d" waves --file TASKS.md --write "$d/AI.md"
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
name = lambda r: r['title'].rstrip(' —')
assert [name(r) for r in d['now'].values()] == ['Bug 1'], d['now']
assert [name(r) for r in d['next']['general']] == ['Bug 2', 'Bug 3', 'Bug 4', 'Bug 5', 'Urgent plain'], d['next']
assert d['summary']['bugs'] == 6 and d['summary']['bugs_hidden'] == 1, d['summary']
assert d['bugs_hidden'] == {'general': 1}, d['bugs_hidden']
assert all(r['bug'] for r in d['now'].values()), d['now']
PYEOF
grep -q 'Bug 5' "$d/AI.md" || fail "Bug 5 should render"
grep -q 'Bug 6' "$d/AI.md" && fail "Bug 6 should be hidden from the rendered file"
grep -q '1 more bug row' "$d/AI.md" || fail "hidden count note missing from the rendered file"
mkdir -p "$d/.claude"
printf '{"pipeline":{"action_items":{"max_bugs_per_lane":2}}}' > "$d/.claude/project.json"
run_ct "$d" waves --file TASKS.md
waves_check <<'PYEOF'
assert d['summary']['bugs_hidden'] == 4 and d['summary']['bugs'] == 6, d['summary']
PYEOF
printf '{"pipeline":{"action_items":{"max_bugs_per_lane":"lots"}}}' > "$d/.claude/project.json"
run_ct "$d" waves --file TASKS.md
waves_check <<'PYEOF'
assert d['summary']['bugs_hidden'] == 1, d['summary']
PYEOF
ok

CASE="close-tasks waves: the hub rule still works with a bug row present"
d="$(ct_dir bug5)"
wv_hub_fixture "$d" .claude-plugin/plugin.json r p q
printf -- '- [ ] (P1) Loose bug \xe2\x80\x94 _bug_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['conflicts'] == [] and d['summary']['hub_files'] == 1, d['summary']
assert d['summary']['bugs'] == 1, d['summary']
assert sorted(d['now']) == ['general', 'l-p', 'l-q', 'l-r'], d['now']
PYEOF
ok

CASE="close-tasks waves: a (P0) row parses priority P0 and sorts ahead of P1"
d="$(ct_dir p0)"
printf '## Active / Pending
- [ ] (P1) Later one
- [ ] (P0) Sev zero
' > "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
r = list(d['now'].values())[0]
assert r['priority'] == 'P0' and r['title'] == 'Sev zero', d['now']
assert [x['priority'] for x in d['next']['general']] == ['P1'], d['next']
PYEOF
ok

CASE="close-tasks rows --tag bug: priority + title fields, no dangling separator"
d="$(ct_dir rowsprio)"
printf -- '## Active / Pending
- [ ] (P0) Crash on save — _bug_
- [ ] (P2) Not a bug
' > "$d/TASKS.md"
run_ct "$d" rows --tag bug --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
m = d['matched']
assert len(m) == 1 and m[0]['priority'] == 'P0' and m[0]['title'] == 'Crash on save', m
PYEOF
ok

CASE="close-tasks board: a row with no separator still sheds a trailing tag run (close-out's _completed_at:)"
d="$(ct_dir notrailer)"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P2) Do X _plan: foo_ \xc2\xb7 _phase: 2_\n\n## Done\n' >> "$d/TASKS.md"
printf -- '- [x] (P2) Hand row closed _completed_at: 2026-10-12_\n' >> "$d/TASKS.md"
run_ct "$d" board --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert [t['title'] for t in d['tasks']] == ['Do X', 'Hand row closed'], d['tasks']
PYEOF
ok

CASE="close-tasks waves: a bug row's bug-hunts report is not its plan; its (path:line) gives its files and lane"
d="$(ct_dir bugfiles)"
mkdir -p "$d/plans/bug-hunts"
printf '# report\n\n- src/a.py\n- src/b.py\n' > "$d/plans/bug-hunts/2026-10-12-repo.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Off by one (src/a.py:7) \xe2\x80\x94 plans/bug-hunts/2026-10-12-repo.md _bug_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) Bad default (src/b.py:3) \xe2\x80\x94 plans/bug-hunts/2026-10-12-repo.md _bug_\n' >> "$d/TASKS.md"
run_ct "$d" waves --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['unknown_files'] == [], d['unknown_files']
assert d['conflicts'] == [], d['conflicts']
PYEOF
ok

# ── ask-gate.sh + question-advice.sh: approval ledger and the AskUserQuestion gate ──

ASK_HOOK="$PLUGIN_ROOT/scripts/hooks/ask-gate.sh"
ADVICE="$PLUGIN_ROOT/scripts/question-advice.sh"
ask_dir() {
  local d="$ROOT_TMP/ask-$1"; mkdir -p "$d/.claude"
  printf '%s' '{"pipeline": {"question_advisor": {"enabled": true, "gate": true}}}' > "$d/.claude/project.json"
  printf '%s' "$d"
}
ask_payload() { # $@ = question texts
  "$REAL_PY_ABS" - "$@" <<'PYEOF'
import json, sys
print(json.dumps({"tool_name": "AskUserQuestion", "tool_input": {"questions": [
    {"question": q, "header": "h", "options": [{"label": "a"}, {"label": "b"}]} for q in sys.argv[1:]]}}))
PYEOF
}
run_ask() { CLAUDE_PROJECT_DIR="$1" bash "$ASK_HOOK" <<<"$2"; }
approve() { CLAUDE_PROJECT_DIR="$1" bash "$ADVICE" approve <<<"$2" >/dev/null; }
age_approval() { # $1=dir $2=seconds to subtract from every approval timestamp
  "$REAL_PY_ABS" - "$1/.claude/pipeline/_advice/approved.json" "$2" <<'PYEOF'
import json, sys
p = sys.argv[1]
a = json.load(open(p))
a["approvals"] = {h: t - int(sys.argv[2]) for h, t in a["approvals"].items()}
json.dump(a, open(p, "w"))
PYEOF
}

CASE="ask-gate: inert without the gate opted in"
d="$ROOT_TMP/ask-inert"; mkdir -p "$d/.claude"
printf '%s' '{"pipeline": {"question_advisor": {"enabled": true}}}' > "$d/.claude/project.json"
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_empty "$out"

CASE="ask-gate: inert with no project.json"
d="$ROOT_TMP/ask-nocfg"; mkdir -p "$d"
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_empty "$out"

CASE="ask-gate: allows a freshly approved question"
d="$(ask_dir allow)"
approve "$d" '["Which one?"]'
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_empty "$out"

CASE="ask-gate: denies an unapproved question (missing _advice dir)"
d="$(ask_dir nodir)"
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_match "$out" '"permissionDecision": "deny"'
assert_match "$out" 'operator-gate.md'

CASE="ask-gate: denies a question not in the approved list"
d="$(ask_dir other)"
approve "$d" '["Which one?"]'
out="$(run_ask "$d" "$(ask_payload 'Something else?')")"
assert_match "$out" '"permissionDecision": "deny"'

CASE="ask-gate: multi-question payload with one unapproved is denied"
d="$(ask_dir multi)"
approve "$d" '["First?","Second?"]'
out="$(run_ask "$d" "$(ask_payload 'First?' 'Second?' 'Third?')")"
assert_match "$out" '"permissionDecision": "deny"'

CASE="ask-gate: empty hashes deny"
d="$(ask_dir empty)"
approve "$d" '[]'
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_match "$out" '"permissionDecision": "deny"'

CASE="ask-gate: stale approval (over 45 minutes) is denied"
d="$(ask_dir stale)"
approve "$d" '["Which one?"]'
age_approval "$d" 2760
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_match "$out" '"permissionDecision": "deny"'

CASE="ask-gate: a future written_at is denied"
d="$(ask_dir future)"
approve "$d" '["Which one?"]'
age_approval "$d" -3600
out="$(run_ask "$d" "$(ask_payload 'Which one?')")"
assert_match "$out" '"permissionDecision": "deny"'

CASE="ask-gate: the off flag file allows"
d="$(ask_dir off)"
mkdir -p "$d/.claude/pipeline/_advice"; : > "$d/.claude/pipeline/_advice/off"
out="$(run_ask "$d" "$(ask_payload 'Never approved?')")"
assert_empty "$out"

CASE="ask-gate: malformed stdin allows"
d="$(ask_dir bad)"
out="$(run_ask "$d" 'not json {')"
assert_empty "$out"

CASE="ask-gate: another tool is untouched"
d="$(ask_dir tool)"
out="$(run_ask "$d" '{"tool_name":"Bash","tool_input":{"command":"ls"}}')"
assert_empty "$out"

CASE="ask-gate: approve then check round-trips across whitespace and case"
d="$(ask_dir norm)"
approve "$d" '["  Which   ONE\nshould we keep? "]'
out="$(run_ask "$d" "$(ask_payload 'which one should we keep?')")"
assert_empty "$out"

CASE="ask-gate: CRLF and trailing carriage return hash the same"
d="$(ask_dir crlf)"
approve "$d" '["Line one\r\nLine two\r"]'
out="$(run_ask "$d" "$(ask_payload $'Line one\nLine two')")"
assert_empty "$out"

CASE="question-advice: approve accepts an AskUserQuestion questions array"
d="$(ask_dir arr)"
approve "$d" '{"questions":[{"question":"Alpha?"},{"question":"Beta?"}]}'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Beta?' 'Alpha?')")"
assert_match "$out" '^allow'

CASE="question-advice: check prints deny with a reason"
d="$(ask_dir chk)"
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Nope?')")"
assert_match "$out" '^deny: '

CASE="question-advice: two approves in sequence both stay approved (merge)"
d="$(ask_dir merge)"
approve "$d" '["Alpha?"]'
approve "$d" '["Beta?"]'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Alpha?' 'Beta?')")"
assert_match "$out" '^allow'

CASE="question-advice: a legacy-shape file still checks"
d="$(ask_dir legacy)"
mkdir -p "$d/.claude/pipeline/_advice"
"$REAL_PY_ABS" - "$d/.claude/pipeline/_advice/approved.json" "$ADVICE" "$d" <<'PYEOF'
import hashlib, json, re, sys, time
t = re.sub(r"\s+", " ", "Legacy?").strip().casefold()
json.dump({"written_at": int(time.time()), "hashes": [hashlib.sha256(t.encode()).hexdigest()]}, open(sys.argv[1], "w"))
PYEOF
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Legacy?')")"
assert_match "$out" '^allow'

CASE="question-advice: approve accepts the advisor's {dropped, ask} object"
d="$(ask_dir advisor)"
approve "$d" '{"dropped":[{"question":"Gone?","why":"answered"}],"ask":[{"question":"Kept?"}]}'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Kept?')")"
assert_match "$out" '^allow'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Gone?')")"
assert_match "$out" '^deny: '

CASE="question-advice: an NFKC and casefold variant matches"
d="$(ask_dir nfkc)"
approve "$d" '["Café STRASSE Ａ?"]'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload $'Café strasse A?')")"
assert_match "$out" '^allow'

CASE="question-advice: a stale entry is pruned, a fresh one survives"
d="$(ask_dir prune)"
approve "$d" '["Old?"]'
age_approval "$d" 2760
approve "$d" '["New?"]'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'New?')")"
assert_match "$out" '^allow'
"$REAL_PY_ABS" - "$d/.claude/pipeline/_advice/approved.json" <<'PYEOF'
import json, sys
n = len(json.load(open(sys.argv[1]))["approvals"])
assert n == 1, n
PYEOF

CASE="ask-gate: no-interpreter fallback ignores a gate key outside question_advisor"
d="$ROOT_TMP/ask-nopy-other"; mkdir -p "$d/.claude"
printf '%s' '{"other": {"gate": true}, "pipeline": {"question_advisor": {"enabled": true}}}' > "$d/.claude/project.json"
out="$(hide_from_command_v "python3 python py" env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d"       bash "$ASK_HOOK" <<<"$(ask_payload 'Which one?')")"
assert_empty "$out"

CASE="ask-gate: gate on with no interpreter -> visible systemMessage, never silent"
d="$(ask_dir nopy)"
out="$(hide_from_command_v "python3 python py" env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" \
      bash "$ASK_HOOK" <<<"$(ask_payload 'Which one?')")"
assert_match "$out" '"systemMessage"'
assert_match "$out" 'gate is true but no working Python'

CASE="ask-gate: no-interpreter fallback sees gate after a nested object"
d="$ROOT_TMP/ask-nopy-nested"; mkdir -p "$d/.claude"
printf '%s' '{"pipeline": {"question_advisor": {"limits": {"max": 4}, "gate": true}}}' > "$d/.claude/project.json"
out="$(hide_from_command_v "python3 python py" env -u BRAINSTORM_PYTHON CLAUDE_PROJECT_DIR="$d" \
      bash "$ASK_HOOK" <<<"$(ask_payload 'Which one?')")"
assert_match "$out" 'gate is true but no working Python'

CASE="question-advice: a corrupt ledger is refused and left untouched"
d="$(ask_dir corrupt)"
mkdir -p "$d/.claude/pipeline/_advice"
printf '%s' '{"approvals": {' > "$d/.claude/pipeline/_advice/approved.json"
if CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" approve <<<'["Alpha?"]' >/dev/null 2>&1; then
  fail "approve must exit non-zero on a corrupt ledger"
fi
[ "$(cat "$d/.claude/pipeline/_advice/approved.json")" = '{"approvals": {' ] || fail "the corrupt ledger was rewritten"
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Alpha?')")"
assert_match "$out" '^deny: unreadable'

CASE="question-advice: an unknown ledger shape is refused and left untouched"
d="$(ask_dir unknown)"
mkdir -p "$d/.claude/pipeline/_advice"
printf '%s' '{"theirs": ["not ours"]}' > "$d/.claude/pipeline/_advice/approved.json"
if CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" approve <<<'["Alpha?"]' >/dev/null 2>&1; then
  fail "approve must exit non-zero on an unknown ledger shape"
fi
assert_match "$(cat "$d/.claude/pipeline/_advice/approved.json")" 'not ours'

CASE="question-advice: one bad entry is skipped, the rest of the ledger survives"
d="$(ask_dir badentry)"
approve "$d" '["Alpha?"]'
"$REAL_PY_ABS" - "$d/.claude/pipeline/_advice/approved.json" <<'PYEOF'
import json, sys
p = sys.argv[1]
a = json.load(open(p))
a["approvals"]["junk"] = "not-a-time"
json.dump(a, open(p, "w"))
PYEOF
approve "$d" '["Beta?"]'
out="$(CLAUDE_PROJECT_DIR="$d" bash "$ADVICE" check <<<"$(ask_payload 'Alpha?' 'Beta?')")"
assert_match "$out" '^allow'

# ── close-tasks.sh add: one appended row, never an edit ─────────────────────

EM="$(printf '\xe2\x80\x94')"
CASE="close-tasks add: active row lands in Active / Pending with a start stamp; open row is plain"
d="$(ct_dir add1)"
printf '# T\n\n## Active / Pending\n\n- [ ] first\n\n## Done\n\n- [x] old\n' > "$d/TASKS.md"
run_ct "$d" add --file TASKS.md --state active --text "lane: x $EM no brief"
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"added": true'
run_ct "$d" add --file TASKS.md --text "queued step"
assert_rc "$CT_RC" 0
[ "$(sed -n '5,7p' "$d/TASKS.md" | tr '\n' '|')" = "- [ ] first|- [~] lane: x $EM no brief _started_at: $(date -u +%Y-%m-%d)_|- [ ] queued step|" ] \
  || { cat "$d/TASKS.md"; fail "rows not appended in order"; }
grep -q '^- \[x\] old$' "$d/TASKS.md" || fail "an existing row was edited"
ok

CASE="close-tasks add: --unless skips when any row holds the needle, and --dry-run writes nothing"
d="$(ct_dir add2)"
printf '## Active / Pending\n\n- [~] lane: x %s brief\n' "$EM" > "$d/TASKS.md"
cp "$d/TASKS.md" "$d/before.md"
run_ct "$d" add --file TASKS.md --state active --unless "lane: x" --text "lane: x $EM again"
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"skipped": true'
cmp -s "$d/TASKS.md" "$d/before.md" || fail "skipped add still wrote"
run_ct "$d" add --file TASKS.md --text "fresh" --dry-run
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"row": "- \[ \] fresh"'
cmp -s "$d/TASKS.md" "$d/before.md" || fail "dry-run wrote"
ok

CASE="close-tasks add: pipeline.tasks.append_command receives the row file and replaces the direct write"
d="$(ct_dir add3)"
printf '## Active / Pending\n' > "$d/TASKS.md"
cp "$d/TASKS.md" "$d/before.md"
printf '{"pipeline":{"tasks":{"append_command":"cat {rows_file} >> appended.txt; echo {tasks_file} >> appended.txt"}}}\n' > "$d/.claude/project.json"
run_ct "$d" add --file TASKS.md --text "via appender"
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" 'append_command'
grep -q '^- \[ \] via appender$' "$d/appended.txt" || fail "appender did not get the row: $(cat "$d/appended.txt" 2>&1)"
grep -q 'TASKS.md$' "$d/appended.txt" || fail "{tasks_file} not substituted"
cmp -s "$d/TASKS.md" "$d/before.md" || fail "script wrote TASKS.md itself despite append_command"
ls "$d"/.add-row-* >/dev/null 2>&1 && fail "temp row file left behind"
ok

CASE="close-tasks close --scope resolved ticks an added row"
d="$(ct_dir add4)"
printf '## Active / Pending\n' > "$d/TASKS.md"
run_ct "$d" add --file TASKS.md --state active --text "lane: y $EM b"
printf 'lane: y %s\n' "$EM" > "$d/ids.txt"
run_ct "$d" close --file TASKS.md --scope resolved --ids-file ids.txt
assert_rc "$CT_RC" 0
grep -q '^- \[x\] lane: y' "$d/TASKS.md" || fail "row not ticked: $(cat "$d/TASKS.md")"
ok

# ── close-tasks.sh next / mark / tag manual: the row primitives of the unattended loop ──

next_fixture() {
  local d="$1"
  mkdir -p "$d/plans"
  printf '#### Phase 1\nFiles: `src/a.py`\n' > "$d/plans/p.md"
  printf '## Active / Pending\n' > "$d/TASKS.md"
  printf -- '- [ ] (P2) Beta thing \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
  printf -- '- [ ] (P1) Alpha work\n' >> "$d/TASKS.md"
  printf -- '- [ ] (P0) Needs a human \xe2\x80\x94 _manual_\n' >> "$d/TASKS.md"
  printf -- '- [ ] Untriaged bug \xe2\x80\x94 _bug_\n' >> "$d/TASKS.md"
  printf -- '- [ ] (P0) Held back \xe2\x80\x94 _after: p:1_\n' >> "$d/TASKS.md"
  printf -- '- [~] (P3) Gamma in flight\n\n## Done\n- [x] (P0) Old \xe2\x80\x94 _completed_at: 2026-01-01_\n' >> "$d/TASKS.md"
}

CASE="close-tasks next: [~] first, then priority; skips _manual_, an untriaged _bug_ and a row behind an open _after:; text is an exact needle"
d="$(ct_dir nx1)"
next_fixture "$d"
run_ct "$d" next --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['slug'] == 'gamma-in-flight' and d['state'] == 'in_progress' and d['line'] == 7, d
assert d['text'] == '(P3) Gamma in flight', d
PYEOF
run_ct "$d" mark --file TASKS.md --row "(P3) Gamma in flight" --state done
assert_rc "$CT_RC" 0
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'alpha-work' and d['state'] == 'open' and d['line'] == 3, d
PYEOF
run_ct "$d" mark --file TASKS.md --row "(P1) Alpha work" --state done
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'beta-thing', d
PYEOF
run_ct "$d" mark --file TASKS.md --row "Beta thing" --state done
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'held-back', d
PYEOF
run_ct "$d" mark --file TASKS.md --row "(P0) Held back" --state done
run_ct "$d" next --file TASKS.md
assert_rc "$CT_RC" 0
[ "$CT_OUT" = "{}" ] || fail "only skipped rows remain, want {}: $CT_OUT"
ok

CASE="close-tasks next: slugs are [a-z0-9-], at most 40 characters, and a collision gets -2"
d="$(ct_dir nx2)"
printf '## Active / Pending\n- [ ] (P1) Add the Widget, now! (really) %s the long tail of a very long row title\n- [ ] (P2) Same title\n- [ ] (P3) Same-title!\n' "$EM" > "$d/TASKS.md"
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
import re
assert re.fullmatch(r'[a-z0-9-]{1,40}', d['slug']) and not d['slug'].startswith('-'), d
PYEOF
run_ct "$d" mark --file TASKS.md --row "(P1) Add the Widget" --state done
printf 'same-title\t2\n' > "$d/fails.tsv"
run_ct "$d" next --file TASKS.md --failures fails.tsv
waves_check <<'PYEOF'
assert d['slug'] == 'same-title-2', d
PYEOF
ok

CASE="close-tasks next: a row at max_row_failures in the failures file is skipped; the key in project.json moves the limit"
d="$(ct_dir nx3)"
next_fixture "$d"
run_ct "$d" mark --file TASKS.md --row "(P3) Gamma in flight" --state done
printf 'alpha-work\t2\r\nbeta-thing\t1\n' > "$d/fails.tsv"
run_ct "$d" next --file TASKS.md --failures fails.tsv
waves_check <<'PYEOF'
assert d['slug'] == 'beta-thing', d
PYEOF
printf '{"pipeline":{"loop":{"max_row_failures":3}}}\n' > "$d/.claude/project.json"
run_ct "$d" next --file TASKS.md --failures fails.tsv
waves_check <<'PYEOF'
assert d['slug'] == 'alpha-work', d
PYEOF
mkdir -p "$d/.claude/parallel"; printf 'alpha-work\t2\nbeta-thing\t2\n' > "$d/.claude/parallel/loop-failures.tsv"
printf '{}\n' > "$d/.claude/project.json"
run_ct "$d" next --file TASKS.md
[ "$CT_OUT" = "{}" ] || fail "the default failures file beside TASKS.md was not read: $CT_OUT"
ok

CASE="close-tasks next: with action items enabled only the now wave is eligible, and an empty wave is {}"
d="$(ct_dir nx4)"
mkdir -p "$d/plans"
printf '#### Phase 1\nFiles: `src/a.py`\n#### Phase 2\nFiles: `src/b.py`\n' > "$d/plans/p.md"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [ ] (P1) Second \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n' >> "$d/TASKS.md"
printf -- '- [ ] (P2) First \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_\n' >> "$d/TASKS.md"
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'second', d
PYEOF
printf '{"pipeline":{"action_items":{"enabled":true}}}\n' > "$d/.claude/project.json"
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'first', d
PYEOF
run_ct "$d" mark --file TASKS.md --row "(P2) First" --state done
run_ct "$d" next --file TASKS.md
waves_check <<'PYEOF'
assert d['slug'] == 'second', d
PYEOF
printf '## Active / Pending\n- [ ] (P1) Second \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 2_\n- [ ] (P2) First \xe2\x80\x94 plans/p.md _plan: p_ \xc2\xb7 _phase: 1_ \xc2\xb7 _manual_\n' > "$d/TASKS.md"
run_ct "$d" next --file TASKS.md
assert_rc "$CT_RC" 0
[ "$CT_OUT" = "{}" ] || fail "an empty now wave must print {}: $CT_OUT"
ok

CASE="close-tasks mark: open/active edit the checkbox in place; done moves the row to ## Done with a stamp; refusals write nothing"
d="$(ct_dir mk1)"
printf '## Active / Pending\n- [ ] (P1) Alpha work\n- [ ] (P2) Beta work\n- [ ] (P2) Beta work two\n\n## Done\n- [x] Older\n' > "$d/TASKS.md"
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state active
assert_rc "$CT_RC" 0
grep -qx -- '- \[~\] (P1) Alpha work' "$d/TASKS.md" || fail "active: $(cat "$d/TASKS.md")"
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state active
assert_match "$CT_OUT" '"changed": false'
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state open
grep -qx -- '- \[ \] (P1) Alpha work' "$d/TASKS.md" || fail "open: $(cat "$d/TASKS.md")"
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state done
assert_rc "$CT_RC" 0
grep -qx -- "- \[x\] (P1) Alpha work _completed_at: $(date -u +%Y-%m-%d)_" "$d/TASKS.md" || fail "done stamp: $(cat "$d/TASKS.md")"
[ "$(grep -n 'Alpha work' "$d/TASKS.md" | cut -d: -f1)" -gt "$(grep -n '^## Done' "$d/TASKS.md" | cut -d: -f1)" ] || fail "done row not under ## Done"
cp "$d/TASKS.md" "$d/before.md"
run_ct "$d" mark --file TASKS.md --row "Beta work" --state active
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "ambiguous"'
run_ct "$d" mark --file TASKS.md --row "Nope" --state active
assert_rc "$CT_RC" 1
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state open
assert_rc "$CT_RC" 1
run_ct "$d" mark --file TASKS.md --row "Beta work two" --state bogus
assert_rc "$CT_RC" 1
run_ct "$d" mark --file TASKS.md --row "Beta work two"
assert_rc "$CT_RC" 1
cmp -s "$d/TASKS.md" "$d/before.md" || fail "a refused mark wrote"
ok

CASE="close-tasks mark: CRLF TASKS.md keeps CRLF on every line"
d="$(ct_dir mk2)"
printf '## Active / Pending\r\n- [ ] (P1) Alpha work\r\n- [ ] Beta\r\n\r\n## Done\r\n' > "$d/TASKS.md"
run_ct "$d" mark --file TASKS.md --row "Alpha work" --state active
run_ct "$d" mark --file TASKS.md --row "Beta" --state done
assert_rc "$CT_RC" 0
[ "$(grep -c '' "$d/TASKS.md")" -eq "$(grep -c $'\r$' "$d/TASKS.md")" ] || fail "a line lost its CR: $(od -c "$d/TASKS.md" | head -20)"
ok

CASE="close-tasks mark: the --row needle ignores case, and still needs a whole token"
d="$(ct_dir mk3)"
printf '## Active / Pending\n- [ ] (P2) Wrap-up step 31: close the tile desk\n- [ ] (P2) tools-gate-wiring follow-up\n\n## Done\n' > "$d/TASKS.md"
run_ct "$d" mark --file TASKS.md --row "wrap-up step 31" --state done
assert_rc "$CT_RC" 0
grep -q -- '- \[x\] (P2) Wrap-up step 31:' "$d/TASKS.md" || fail "a lower-case needle did not close the row: $(cat "$d/TASKS.md")"
cp "$d/TASKS.md" "$d/before.md"
run_ct "$d" mark --file TASKS.md --row "Gate-Wiring" --state done
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "no_match"'
run_ct "$d" mark --file TASKS.md --row "Commerce-Gate" --state done
assert_rc "$CT_RC" 1
cmp -s "$d/TASKS.md" "$d/before.md" || fail "a part-token needle wrote"
run_ct "$d" mark --file TASKS.md --row "TOOLS-GATE-WIRING" --state active
assert_rc "$CT_RC" 0
grep -q -- '- \[~\] (P2) tools-gate-wiring' "$d/TASKS.md" || fail "an upper-case whole-token needle did not match: $(cat "$d/TASKS.md")"
ok

CASE="close-tasks open_sections: mark and tag refuse a row under another heading with not_open_section; listed in pipeline.tasks.open_sections they accept it, while next and add still ignore that heading"
d="$(ct_dir os1)"
printf '## Active / Pending\n\n## Roadmap 2026-10-03\n- [ ] (P1) WP-25 vendor wait\n\n## Done\n' > "$d/TASKS.md"
cp "$d/TASKS.md" "$d/before.md"
run_ct "$d" mark --file TASKS.md --row "WP-25" --state active
assert_rc "$CT_RC" 1
assert_match "$CT_OUT" '"code": "not_open_section"'
assert_match "$CT_OUT" 'Roadmap 2026-10-03'
run_ct "$d" tag --file TASKS.md --row "WP-25" --add bug
assert_match "$CT_OUT" '"code": "not_open_section"'
cmp -s "$d/TASKS.md" "$d/before.md" || fail "a refused mark or tag wrote"
printf '{"pipeline":{"tasks":{"open_sections":["Roadmap"]}}}\n' > "$d/.claude/project.json"
run_ct "$d" next --file TASKS.md
[ "$CT_OUT" = "{}" ] || fail "next took a row from a listed heading: $CT_OUT"
run_ct "$d" mark --file TASKS.md --row "WP-25" --state active
assert_rc "$CT_RC" 0
grep -qx -- '- \[~\] (P1) WP-25 vendor wait' "$d/TASKS.md" || fail "listed mark: $(cat "$d/TASKS.md")"
run_ct "$d" add --file TASKS.md --text "Fresh row"
[ "$(grep -n 'Fresh row' "$d/TASKS.md" | cut -d: -f1)" -lt "$(grep -n '^## Roadmap' "$d/TASKS.md" | cut -d: -f1)" ] || fail "add wrote outside Active / Pending: $(cat "$d/TASKS.md")"
ok

CASE="close-tasks candidates: drops _manual_, behind-an-open-_after:, queued and failure-capped rows with counts; listed headings join; --limit caps what is shown, not the total"
d="$(ct_dir cd1)"
next_fixture "$d"
printf '\n## Roadmap\n- [ ] (P2) Road one\n- [ ] Road two\n' >> "$d/TASKS.md"
mkdir -p "$d/.claude/parallel"
printf '| lane | row | state | starts when | reviewer | notes |\n|---|---|---|---|---|---|\n| a | Alpha work | QUEUED | now | sonnet | |\n' > "$d/.claude/parallel/queue.md"
printf 'beta-thing\t2\n' > "$d/.claude/parallel/loop-failures.tsv"
run_ct "$d" candidates --file TASKS.md
assert_rc "$CT_RC" 0
waves_check <<'PYEOF'
assert d['dropped'] == {'manual': 1, 'after_open': 1, 'queued': 1, 'failed': 1}, d['dropped']
assert [c['text'] for c in d['candidates']] == ['(P3) Gamma in flight', 'Untriaged bug — _bug_'], d
assert d['candidates'][1]['bug'] is True and d['candidates'][0]['state'] == 'in_progress', d
PYEOF
printf '{"pipeline":{"tasks":{"open_sections":["roadmap"]}}}\n' > "$d/.claude/project.json"
run_ct "$d" candidates --file TASKS.md --limit 2
waves_check <<'PYEOF'
assert d['total'] == 4 and d['shown'] == 2 and d['open_sections'] == ['roadmap'], d
PYEOF
run_ct "$d" candidates --file TASKS.md
waves_check <<'PYEOF'
assert [c['section'] for c in d['candidates']][1:3] == ['Roadmap', 'Active / Pending'], d
PYEOF
run_ct "$d" candidates --file TASKS.md --limit x
assert_rc "$CT_RC" 2
ok

CASE="close-tasks tag --add manual --evidence REASON: parks a row with _manual_ (reason not checked against a plan), idempotent, and next skips it"
d="$(ct_dir mn1)"
printf '## Active / Pending\n- [ ] (P1) Alpha work\n- [ ] (P2) Beta work\n' > "$d/TASKS.md"
run_ct "$d" tag --file TASKS.md --row "Alpha work" --add manual
assert_rc "$CT_RC" 0
grep -q 'Alpha work .*_manual_$' "$d/TASKS.md" || fail "manual not appended: $(cat "$d/TASKS.md")"
run_ct "$d" tag --file TASKS.md --row "Beta work" --add manual --evidence "failed twice: the runner made no commit"
assert_rc "$CT_RC" 0
assert_match "$CT_OUT" '"reason": "failed twice: the runner made no commit"'
run_ct "$d" tag --file TASKS.md --row "Beta work" --add manual --evidence "again"
assert_match "$CT_OUT" '"changed": false'
run_ct "$d" tag --file TASKS.md --row "Alpha work" --add manual --evidence "   "
assert_rc "$CT_RC" 1
run_ct "$d" next --file TASKS.md
[ "$CT_OUT" = "{}" ] || fail "a parked row must not be taken: $CT_OUT"
run_ct "$d" tag --file TASKS.md --row "Alpha work" --remove manual
grep -q 'Alpha work$' "$d/TASKS.md" || fail "manual not removed: $(cat "$d/TASKS.md")"
ok

# ── stage-template.sh: PostToolUse(Bash) injection of the stage template body ──
ST_HOOK="$PLUGIN_ROOT/scripts/hooks/stage-template.sh"
ST_PAYLOAD='{"tool_name":"Bash","tool_input":{"command":"echo ok > .claude/pipeline/demo/run.json"}}'

# st_proj <name> <stage> [status] [project.json body]: scratch project with one envelope.
st_proj() {
  local d="$ROOT_TMP/st-$1"
  mkdir -p "$d/.claude/pipeline/demo" "$d/home"
  local cfg='{"pipeline":{"stage_templates":"inject"}}'
  [ -z "${4:-}" ] || cfg="$4"
  printf '%s' "$cfg" > "$d/.claude/project.json"
  printf '{"status": "%s", "feature_slug": "demo", "stage": "%s"}' "${3:-in_progress}" "$2" > "$d/.claude/pipeline/demo/run.json"
  printf '%s' "$d"
}
# st_run <project dir> [payload] [hook script]: run the hook the way the harness does.
st_run() {
  env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1/home" \
    bash "${3:-$ST_HOOK}" <<<"${2:-$ST_PAYLOAD}"
}

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] stage-template cases: could not resolve an absolute python path on this host"
else
  CASE="stage-template: silent when pipeline.stage_templates is unset"
  d="$(st_proj unset implement in_progress '{"pipeline":{}}')"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: silent when pipeline.stage_templates is off"
  d="$(st_proj off implement in_progress '{"pipeline":{"stage_templates":"off"}}')"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: silent for a Bash command that does not touch run.json"
  d="$(st_proj nocmd implement)"
  assert_empty "$(st_run "$d" '{"tool_name":"Bash","tool_input":{"command":"ls .claude/pipeline"}}')"
  assert_empty "$(st_run "$d" '{"tool_name":"Bash","tool_input":{"command":"cat run.json"}}')"

  CASE="stage-template: silent for a non-Bash tool"
  d="$(st_proj nonbash implement)"
  assert_empty "$(st_run "$d" '{"tool_name":"Write","tool_input":{"command":".claude/pipeline/demo/run.json"}}')"

  CASE="stage-template: silent on unparseable stdin"
  d="$(st_proj garbage implement)"
  assert_empty "$(st_run "$d" 'not json .claude/pipeline run.json')"

  CASE="stage-template: injects the template body once on a stage change"
  d="$(st_proj inject implement)"
  out="$(st_run "$d")"
  assert_match "$out" '"hookEventName": "PostToolUse"'
  assert_match "$out" 'run demo entered stage implement'
  [ "$(cat "$d/.claude/pipeline/demo/.stage-seen")" = "implement" ] || fail ".stage-seen was not recorded"
  assert_match "$out" 'Implementation agent prompt'

  CASE="stage-template: silent on a rewrite with the same stage"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: a JSON-escaped backslash path also triggers it"
  d2="$(st_proj bslash implement)"
  out="$(st_run "$d2" '{"tool_name":"Bash","tool_input":{"command":"type .claude\\pipeline\\demo\\run.json"}}')"
  assert_match "$out" 'entered stage implement'

  CASE="stage-template: injects again after .stage-seen is removed"
  rm -f "$d/.claude/pipeline/demo/.stage-seen"
  assert_match "$(st_run "$d")" 'entered stage implement'

  CASE="stage-template: a new stage injects its own template"
  printf '{"status": "in_progress", "feature_slug": "demo", "stage": "validate"}' > "$d/.claude/pipeline/demo/run.json"
  out="$(st_run "$d")"
  assert_match "$out" 'entered stage validate'
  [ "$(cat "$d/.claude/pipeline/demo/.stage-seen")" = "validate" ] || fail ".stage-seen did not move to validate"

  CASE="stage-template: a CRLF stage value and .stage-seen are normalised"
  d="$(st_proj crlf implement)"
  printf '{"status": "in_progress", "feature_slug": "demo", "stage": "implement\\r"}' > "$d/.claude/pipeline/demo/run.json"
  printf 'implement\r\n' > "$d/.claude/pipeline/demo/.stage-seen"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: silent for an unknown stage"
  d="$(st_proj unknown no-such-stage)"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: silent for a lane sidecar stage"
  d="$(st_proj lane implement-api)"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: silent for plan-validate"
  d="$(st_proj planval plan-validate)"
  assert_empty "$(st_run "$d")"

  for st_status in complete paused failed; do
    CASE="stage-template: a $st_status envelope is skipped"
    d="$(st_proj "term-$st_status" implement "$st_status")"
    assert_empty "$(st_run "$d")"
  done

  CASE="stage-template: two live envelopes each inject once"
  d="$(st_proj two implement)"
  mkdir -p "$d/.claude/pipeline/other"
  printf '{"status": "in_progress", "feature_slug": "other", "stage": "sanity-check"}' > "$d/.claude/pipeline/other/run.json"
  out="$(st_run "$d")"
  assert_match "$out" 'run demo entered stage implement'
  assert_match "$out" 'run other entered stage sanity-check'
  assert_empty "$(st_run "$d")"

  CASE="stage-template: review stage is silent without pipeline.review_fix.enabled"
  d="$(st_proj review-off review)"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: review stage injects with pipeline.review_fix.enabled"
  d="$(st_proj review-on review in_progress '{"pipeline":{"stage_templates":"inject","review_fix":{"enabled":true}}}')"
  assert_match "$(st_run "$d")" 'entered stage review'

  CASE="stage-template: generate-evals is silent without eval.runner"
  d="$(st_proj evals-off generate-evals)"
  assert_empty "$(st_run "$d")"

  CASE="stage-template: generate-evals injects with eval.runner set"
  d="$(st_proj evals-on generate-evals in_progress '{"pipeline":{"stage_templates":"inject"},"eval":{"runner":"echo ok"}}')"
  assert_match "$(st_run "$d")" 'entered stage generate-evals'

  CASE="stage-template: no template found anywhere is silent"
  d="$(st_proj notpl implement)"
  mkdir -p "$d/plugin/scripts/hooks" "$d/plugin/skills/sdlc/templates"
  cp "$ST_HOOK" "$PYRESOLVE_HOOK" "$d/plugin/scripts/hooks/"
  assert_empty "$(st_run "$d" "$ST_PAYLOAD" "$d/plugin/scripts/hooks/stage-template.sh")"

  CASE="stage-template: falls back to the project's installed templates"
  mkdir -p "$d/.claude/skills/sdlc/templates"
  printf 'PROJECT-COPY-MARKER\n' > "$d/.claude/skills/sdlc/templates/stage-2-implement.md"
  assert_match "$(st_run "$d" "$ST_PAYLOAD" "$d/plugin/scripts/hooks/stage-template.sh")" 'PROJECT-COPY-MARKER'

  CASE="stage-template: falls back to the user-level templates"
  d="$(st_proj homefb implement)"
  mkdir -p "$d/plugin/scripts/hooks" "$d/plugin/skills/sdlc/templates" "$d/home/.claude/skills/sdlc/templates"
  cp "$ST_HOOK" "$PYRESOLVE_HOOK" "$d/plugin/scripts/hooks/"
  printf 'HOME-COPY-MARKER\n' > "$d/home/.claude/skills/sdlc/templates/stage-2-implement.md"
  assert_match "$(st_run "$d" "$ST_PAYLOAD" "$d/plugin/scripts/hooks/stage-template.sh")" 'HOME-COPY-MARKER'

  CASE="stage-template: a body with quotes, backslashes and CRLF round-trips as valid JSON"
  d="$(st_proj json implement)"
  mkdir -p "$d/plugin/scripts/hooks" "$d/plugin/skills/sdlc/templates"
  cp "$ST_HOOK" "$PYRESOLVE_HOOK" "$d/plugin/scripts/hooks/"
  printf 'say "hi" and C:\\path\\to\\file\r\ntab\there \\n literal and unicode caf\xc3\xa9\r\n' \
    > "$d/plugin/skills/sdlc/templates/stage-2-implement.md"
  out="$(st_run "$d" "$ST_PAYLOAD" "$d/plugin/scripts/hooks/stage-template.sh")"
  "$REAL_PY_ABS" - "$out" <<'PYEOF'
import json, sys
ctx = json.loads(sys.argv[1])["hookSpecificOutput"]["additionalContext"]
assert 'say "hi" and C:\\path\\to\\file\n' in ctx, ctx
assert "\r" not in ctx, ctx
assert "\\n literal" in ctx, ctx
assert "caf\u00e9" in ctx, ctx
PYEOF
  ok

  CASE="stage-template: a template over the cap is cut at a heading with a truncation pointer"
  d="$(st_proj cap review in_progress '{"pipeline":{"stage_templates":"inject","review_fix":{"enabled":true}}}')"
  mkdir -p "$d/plugin/scripts/hooks" "$d/plugin/skills/sdlc/templates"
  cp "$ST_HOOK" "$PYRESOLVE_HOOK" "$d/plugin/scripts/hooks/"
  "$REAL_PY_ABS" - "$d/plugin/skills/sdlc/templates/stage-5.7-review-fix.md" <<'PYEOF'
import sys
parts = ["# Top\n"]
for i in range(1, 9):
    parts.append(f"\n## Section {i}\n\n" + ("filler line for the cap test\n" * 40))
open(sys.argv[1], "w", encoding="utf-8", newline="").write("".join(parts))
PYEOF
  out="$(st_run "$d" "$ST_PAYLOAD" "$d/plugin/scripts/hooks/stage-template.sh")"
  "$REAL_PY_ABS" - "$out" "$d/plugin/skills/sdlc/templates/stage-5.7-review-fix.md" <<'PYEOF'
import json, sys
ctx = json.loads(sys.argv[1])["hookSpecificOutput"]["additionalContext"]
assert len(ctx.encode("utf-8")) < 9400, len(ctx.encode("utf-8"))
assert ctx.rstrip().endswith("stage-5.7-review-fix.md for the rest)"), ctx[-200:]
assert "(truncated - Read " in ctx
body = ctx.split("(truncated - Read")[0].rstrip("\n")
assert body.endswith("filler line for the cap test"), body[-80:]
assert "## Section 1" in body and "## Section 8" not in body
PYEOF
  ok

  CASE="stage-template: reseed-context removes .stage-seen on a compact, not on a startup"
  d="$(st_proj reseed implement)"
  st_run "$d" >/dev/null
  [ -f "$d/.claude/pipeline/demo/.stage-seen" ] || fail ".stage-seen missing before the reseed"
  env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" bash "$RESEED_HOOK" <<<'{"source":"startup","hook_event_name":"SessionStart"}' >/dev/null
  [ -f "$d/.claude/pipeline/demo/.stage-seen" ] || fail "a startup must not clear .stage-seen"
  env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" bash "$RESEED_HOOK" <<<'{"source":"compact","hook_event_name":"SessionStart"}' >/dev/null
  [ ! -f "$d/.claude/pipeline/demo/.stage-seen" ] || fail "a compact must clear .stage-seen"
  assert_match "$(st_run "$d")" 'entered stage implement'
fi

# ── record-decision.sh harvest/prune, gotcha-prune.sh, memory-prune.sh ─────
RECORD_DECISION="$PLUGIN_ROOT/scripts/record-decision.sh"
GOTCHA_PRUNE="$PLUGIN_ROOT/scripts/gotcha-prune.sh"
MP_HOOK="$PLUGIN_ROOT/scripts/hooks/memory-prune.sh"
EMD="$(printf '\xe2\x80\x94')"

CASE="close-tasks close --scope plan: plan_open_remaining counts the plan's rows still open after the close"
d="$ROOT_TMP/mem-open"; mkdir -p "$d"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) Taken row %s plans/p.md _plan: p_\n' "$EMD" >> "$d/TASKS.md"
printf -- '- [ ] (P1) Parked row %s plans/p.md _plan: p_\n' "$EMD" >> "$d/TASKS.md"
printf -- '- [ ] (P1) Other plan row %s plans/q.md _plan: q_\n' "$EMD" >> "$d/TASKS.md"
run_ct "$d" close --file TASKS.md --scope plan --key p --plan-file plans/p.md --dry-run
assert_match "$CT_OUT" '"plan_open_remaining": 1'
d="$ROOT_TMP/mem-open0"; mkdir -p "$d"
printf '## Active / Pending\n' > "$d/TASKS.md"
printf -- '- [~] (P1) Taken row %s plans/p.md _plan: p_\n' "$EMD" >> "$d/TASKS.md"
run_ct "$d" close --file TASKS.md --scope plan --key p --plan-file plans/p.md
assert_match "$CT_OUT" '"plan_open_remaining": 0'

mem_plan() { # <dir> : a plan whose appendix has a /-leading title and an em dash title
  {
    printf '# Plan\n\n#### Phase 1\n- do it\n\n### Appendix: Alternatives Considered\n'
    printf 'Intro line that is not a bullet.\n\n'
    printf -- '- **/slash first.** Not chosen: it needs a daemon\n  and a second process.\n'
    printf -- '- **Em %s dash.** Not chosen: costs more\n' "$EMD"
    printf '    - nested detail that is not a top-level bullet\n\n'
    printf '## After\n- **Not an alternative.** outside the section\n'
  } > "$1/plan.md"
}

CASE="record-decision init: writes the header-only file when absent; a second init leaves an edited file byte-identical"
d="$ROOT_TMP/mem-init"; mkdir -p "$d"
rc=0; out="$(cd "$d" && bash "$RECORD_DECISION" init 2>&1)" || rc=$?
assert_rc "$rc" 0
[ -f "$d/DECISIONS.md" ] || fail "init wrote no DECISIONS.md: $out"
assert_match "$(cat "$d/DECISIONS.md")" '^# DECISIONS.md'
assert_no_match "$(cat "$d/DECISIONS.md")" '^## [0-9]'
printf 'hand edit
' >> "$d/DECISIONS.md"; cp "$d/DECISIONS.md" "$d/before.md"
rc=0; out="$(cd "$d" && bash "$RECORD_DECISION" init 2>&1)" || rc=$?
assert_rc "$rc" 0
assert_match "$out" 'exists'
cmp -s "$d/DECISIONS.md" "$d/before.md" || fail "second init changed an existing DECISIONS.md"

CASE="record-decision harvest: one entry per top-level bullet; nested bullets and text outside the section are ignored"
d="$ROOT_TMP/mem-h1"; mkdir -p "$d"; mem_plan "$d"
out="$(cd "$d" && bash "$RECORD_DECISION" harvest --plan plan.md --slug demo 2>&1)"
assert_match "$out" 'harvest: 2 recorded, 0 already present'
[ "$(grep -c '^## [0-9-]* ' "$d/DECISIONS.md")" = "2" ] || fail "expected 2 headings: $(cat "$d/DECISIONS.md")"
assert_no_match "$(cat "$d/DECISIONS.md")" 'Not an alternative'

CASE="record-decision harvest: a /-leading title is written verbatim"
assert_match "$(cat "$d/DECISIONS.md")" "^## [0-9-]* $EMD /slash first\$"
assert_match "$(cat "$d/DECISIONS.md")" 'rejected:\*\* plan alternative'
assert_match "$(cat "$d/DECISIONS.md")" 'why:\*\* Not chosen: it needs a daemon and a second process.'

CASE="record-decision harvest: an em dash in the title round-trips and dedups on re-run"
assert_match "$(cat "$d/DECISIONS.md")" "^## [0-9-]* $EMD Em $EMD dash\$"
out="$(cd "$d" && bash "$RECORD_DECISION" harvest --plan plan.md --slug demo 2>&1)"
assert_match "$out" 'harvest: 0 recorded, 2 already present'
[ "$(grep -c '^## [0-9-]* ' "$d/DECISIONS.md")" = "2" ] || fail "re-run duplicated entries"

CASE="record-decision harvest: dedups against an entry already added by add"
d="$ROOT_TMP/mem-h2"; mkdir -p "$d"; mem_plan "$d"
(cd "$d" && bash "$RECORD_DECISION" add --title '/slash first' --why 'earlier' >/dev/null)
out="$(cd "$d" && bash "$RECORD_DECISION" harvest --plan plan.md 2>&1)"
assert_match "$out" 'harvest: 1 recorded, 1 already present'

CASE="record-decision harvest: a plan without the section, or no plan file, writes nothing and exits 0"
d="$ROOT_TMP/mem-h3"; mkdir -p "$d"
printf '# Plan\n\n- **Bold.** nothing here\n' > "$d/plan.md"
(cd "$d" && bash "$RECORD_DECISION" harvest --plan plan.md >/dev/null) || fail "non-zero exit"
[ ! -f "$d/DECISIONS.md" ] || fail "wrote DECISIONS.md for a plan without the section"
(cd "$d" && bash "$RECORD_DECISION" harvest --plan missing.md >/dev/null) || fail "non-zero exit for a missing plan"
[ ! -f "$d/DECISIONS.md" ] || fail "wrote DECISIONS.md with no plan file"
ok

CASE="record-decision harvest: a CRLF plan harvests the same entries"
d="$ROOT_TMP/mem-h4"; mkdir -p "$d"; mem_plan "$d"
sed 's/$/\r/' "$d/plan.md" > "$d/plan-crlf.md"
out="$(cd "$d" && bash "$RECORD_DECISION" harvest --plan plan-crlf.md 2>&1)"
assert_match "$out" 'harvest: 2 recorded'
assert_no_match "$(cat "$d/DECISIONS.md")" "$(printf '\r')"

mem_decisions() { # <dir> <n old> : DECISIONS.md with one old-dated entry and <n> recent ones
  local dd="$1" i
  {
    printf '# DECISIONS.md\n\nintro\n\n## 2020-01-01 %s ancient call\n- **why:** old\n' "$EMD"
    for i in $(seq 1 "$2"); do printf '\n## 2026-11-%02d %s recent call %s\n- **why:** r%s\n' $((i % 28 + 1)) "$EMD" "$i" "$i"; done
  } > "$dd/DECISIONS.md"
}

CASE="record-decision prune: moves entries beyond --max and older than --days, keeps an index line"
d="$ROOT_TMP/mem-p1"; mkdir -p "$d"; mem_decisions "$d" 3
out="$(cd "$d" && bash "$RECORD_DECISION" prune --max 2 --days 100000 2>&1)"
assert_match "$out" 'pruned: 2 entries'
[ "$(grep -c '^## [0-9]' "$d/DECISIONS.md")" = "2" ] || fail "source should keep 2: $(cat "$d/DECISIONS.md")"
assert_match "$(cat "$d/DECISIONS.md")" 'intro'
assert_match "$(head -n 12 "$d/DECISIONS.archive.md")" "^## 2020-01-01 $EMD ancient call\$"
assert_match "$(cat "$d/DECISIONS.archive.md")" 'why:\*\* old'

CASE="record-decision prune: re-run is a no-op and the archive is not duplicated"
before="$(cat "$d/DECISIONS.archive.md")"
out="$(cd "$d" && bash "$RECORD_DECISION" prune --max 2 --days 100000 2>&1)"
assert_match "$out" 'nothing to move'
[ "$before" = "$(cat "$d/DECISIONS.archive.md")" ] || fail "archive changed on a re-run"

CASE="record-decision prune: an entry already in the archive is not copied twice when it is still in the source"
d="$ROOT_TMP/mem-p2"; mkdir -p "$d"; mem_decisions "$d" 1
cp "$d/DECISIONS.md" "$d/DECISIONS.md.keep"
(cd "$d" && bash "$RECORD_DECISION" prune --max 5 --days 100 >/dev/null)
cp "$d/DECISIONS.md.keep" "$d/DECISIONS.md"
(cd "$d" && bash "$RECORD_DECISION" prune --max 5 --days 100 >/dev/null)
[ "$(grep -c '^## 2020-01-01' "$d/DECISIONS.archive.md")" = "2" ] || fail "expected the title once as index plus once as entry"
[ "$(grep -c '^## 2020-01-01' "$d/DECISIONS.md")" = "0" ] || fail "source still holds the archived entry"

HUMAN_Q="$PLUGIN_ROOT/scripts/human-questions.sh"
hq() { # <dir> <args...> : run human-questions.sh in <dir>
  local dd="$1"; shift
  # set -e is on: a failing command substitution in a plain assignment would end the suite.
  HQ_RC=0; HQ_OUT="$(cd "$dd" && bash "$HUMAN_Q" "$@" 2>&1)" || HQ_RC=$?
}

CASE="human-questions init: writes a header-only file; an existing hand-kept file stays byte-identical"
d="$ROOT_TMP/hq-init"; mkdir -p "$d"
hq "$d" init; assert_rc "$HQ_RC" 0
[ -f "$d/HUMAN.md" ] || fail "init wrote no HUMAN.md: $HQ_OUT"
assert_match "$(cat "$d/HUMAN.md")" '^# HUMAN.md'
assert_no_match "$(cat "$d/HUMAN.md")" '^## Q'
d="$ROOT_TMP/hq-hand"; mkdir -p "$d"
printf 'my own notes\r\n\r\n## Not a question heading\r\n- kept\r\n' > "$d/HUMAN.md"; cp "$d/HUMAN.md" "$d/before.md"
hq "$d" init; assert_rc "$HQ_RC" 0; assert_match "$HQ_OUT" 'exists'
cmp -s "$d/HUMAN.md" "$d/before.md" || fail "init changed a hand-kept HUMAN.md"

CASE="human-questions add: ids are Q<N>, a whitespace/case/em-dash variant dedups, list shows the open entries"
d="$ROOT_TMP/hq-add"; mkdir -p "$d"
hq "$d" add --question "Ship the  $EMD thing now?" --recommend "yes, ship" --source "tick" --context "c"
assert_rc "$HQ_RC" 0; assert_match "$HQ_OUT" '"id": "Q1"'; assert_match "$HQ_OUT" '"added": true'
hq "$d" add --question "  ship the $EMD   THING now? "
assert_match "$HQ_OUT" '"id": "Q1"'; assert_match "$HQ_OUT" '"added": false'
hq "$d" add --question "A second question"
assert_match "$HQ_OUT" '"id": "Q2"'
[ "$(grep -c '^## Q' "$d/HUMAN.md")" = "2" ] || fail "expected 2 entries: $(cat "$d/HUMAN.md")"
assert_match "$(cat "$d/HUMAN.md")" '^- recommend: yes, ship'
hq "$d" list; assert_match "$HQ_OUT" 'Q1: Ship the'; assert_match "$HQ_OUT" 'recommend: yes, ship'
hq "$d" list --json; assert_match "$HQ_OUT" '"open"'; assert_match "$HQ_OUT" '"id": "Q2"'

CASE="human-questions: a CRLF file with a BOM parses, keeps its non-entry lines and gets the next free id"
d="$ROOT_TMP/hq-crlf"; mkdir -p "$d"
printf '\xef\xbb\xbf# notes\r\n\r\n## Q7 %s old question\r\n- asked: 2020-01-01T00:00:00Z\r\n- recommend: do it\r\n' "$EMD" > "$d/HUMAN.md"
hq "$d" list; assert_match "$HQ_OUT" 'Q7: old question -> recommend: do it'
hq "$d" add --question "old question"; assert_match "$HQ_OUT" '"id": "Q7"'; assert_match "$HQ_OUT" '"added": false'
hq "$d" add --question "new one"; assert_match "$HQ_OUT" '"id": "Q8"'
assert_match "$(cat "$d/HUMAN.md")" '^# notes'
assert_no_match "$(cat "$d/HUMAN.md")" "$(printf '\r')"

CASE="human-questions add: an id is never reused after its entry is answered"
d="$ROOT_TMP/hq-mono"; mkdir -p "$d"
hq "$d" add --question "First?" --recommend "r"; assert_match "$HQ_OUT" '"id": "Q1"'
hq "$d" answer --id Q1 --answer yes; assert_rc "$HQ_RC" 0
hq "$d" add --question "Second?"; assert_match "$HQ_OUT" '"id": "Q2"'
d="$ROOT_TMP/hq-mono2"; mkdir -p "$d"
printf '# hand\n' > "$d/HUMAN.md"
printf '# DECISIONS.md\n\n## 2026-01-01 %s Old\n- **why:** x\n- **evidence:** operator answer 2026-01-01, HUMAN.md Q3\n' "$EMD" > "$d/DECISIONS.md"
hq "$d" add --question "Fresh?"; assert_match "$HQ_OUT" '"id": "Q4"'
assert_match "$(cat "$d/HUMAN.md")" '^<!-- next-id: 5 -->'
assert_match "$(cat "$d/HUMAN.md")" '^# hand'

CASE="human-questions answer yes: records the recommendation in DECISIONS.md first, then removes the entry"
d="$ROOT_TMP/hq-answer"; mkdir -p "$d"
hq "$d" add --question "Use the queue?" --recommend "Use the queue for every landing"
hq "$d" add --question "Second?" --recommend "r2"
hq "$d" answer --id Q1 --answer yes --why "ruled today"; assert_rc "$HQ_RC" 0
assert_match "$(cat "$d/DECISIONS.md")" "^## [0-9-]* $EMD Use the queue\?"
assert_match "$(cat "$d/DECISIONS.md")" 'why:\*\* Use the queue for every landing ruled today'
assert_match "$(cat "$d/DECISIONS.md")" 'evidence:\*\* operator answer [0-9-]*, HUMAN.md Q1'
assert_no_match "$(cat "$d/HUMAN.md")" 'Use the queue'
assert_match "$(cat "$d/HUMAN.md")" '^## Q2'
hq "$d" answer --id Q2 --answer "custom answer"; assert_rc "$HQ_RC" 0
assert_match "$(cat "$d/DECISIONS.md")" 'why:\*\* custom answer'
[ "$(grep -c '^## Q' "$d/HUMAN.md")" = "0" ] || fail "entries left: $(cat "$d/HUMAN.md")"

CASE="human-questions answer: when the decision cannot be recorded the entry stays; an existing decision still removes it"
d="$ROOT_TMP/hq-order"; mkdir -p "$d"
hq "$d" add --question "Order check?" --recommend "go"
mkdir -p "$d/DECISIONS.md"   # a directory: record-decision.sh cannot write it
hq "$d" answer --id Q1 --answer yes
[ "$HQ_RC" != "0" ] || fail "answer succeeded though the decision could not be written"
assert_match "$(cat "$d/HUMAN.md")" '^## Q1'
rmdir "$d/DECISIONS.md"
printf '# DECISIONS.md\n\n## 2026-01-01 %s Order check?\n- **why:** earlier\n' "$EMD" > "$d/DECISIONS.md"
hq "$d" answer --id Q1 --answer yes; assert_rc "$HQ_RC" 0; assert_match "$HQ_OUT" '"decision": "skipped"'
assert_no_match "$(cat "$d/HUMAN.md")" '^## Q1'
hq "$d" answer --id Q9 --answer x; [ "$HQ_RC" != "0" ] || fail "answer of an unknown id succeeded"

CASE="human-questions close: records the source as evidence, then removes the entry"
d="$ROOT_TMP/hq-close"; mkdir -p "$d"
hq "$d" add --question "Already ruled?"
hq "$d" close --id Q1 --reason "ruled in the log" --source "DECISIONS.md:12"; assert_rc "$HQ_RC" 0
assert_match "$(cat "$d/DECISIONS.md")" 'evidence:\*\* DECISIONS.md:12'
assert_no_match "$(cat "$d/HUMAN.md")" '^## Q1'

CASE="human-questions due: false before an entry is old, true once it is, false again after --mark"
d="$ROOT_TMP/hq-due"; mkdir -p "$d"
hq "$d" due --hours 4; assert_match "$HQ_OUT" '"due": false'; assert_match "$HQ_OUT" '"open": 0'
hq "$d" add --question "Fresh question"
hq "$d" due --hours 4; assert_match "$HQ_OUT" '"due": false'; assert_match "$HQ_OUT" '"open": 1'
printf '## Q5 %s Old question\n- asked: 2020-01-01T00:00:00Z\n' "$EMD" >> "$d/HUMAN.md"
hq "$d" due --hours 4; assert_match "$HQ_OUT" '"due": true'
hq "$d" due --hours 4 --mark; assert_match "$HQ_OUT" '"marked": true'
[ -f "$d/.claude/parallel/human-sweep.stamp" ] || fail "--mark wrote no stamp"
hq "$d" due --hours 4; assert_match "$HQ_OUT" '"due": false'
hq "$d" due --hours 4 --stamp human-nudge; assert_match "$HQ_OUT" '"due": true'
hq "$d" due --hours 4 --stamp human-nudge --mark
[ -f "$d/.claude/parallel/human-nudge.stamp" ] || fail "--stamp human-nudge --mark wrote no stamp"
hq "$d" due --hours 4 --stamp "../x"; [ "$HQ_RC" = "2" ] || fail "a bad --stamp name was accepted"

CASE="human-questions add: concurrent adds lose no entry"
d="$ROOT_TMP/hq-conc"; mkdir -p "$d"
for i in 1 2 3 4 5 6; do (cd "$d" && bash "$HUMAN_Q" add --question "concurrent question $i" >/dev/null 2>&1) & done
wait
[ "$(grep -c '^## Q' "$d/HUMAN.md")" = "6" ] || fail "expected 6 entries: $(cat "$d/HUMAN.md")"

mem_gotchas() { # <dir>
  mkdir -p "$1/src"; : > "$1/src/live.py"
  {
    printf '# GOTCHAS.md\n\n## Cat\n\n'
    printf '### Resolved one\n**Status**: resolved\n**Fix**: gone\n\n'
    printf '### Dead paths\n**Paths**: `gone/**`, nothing.py\n**Fix**: x\n\n'
    printf '### Live paths\n**Paths**: src/**\n**Fix**: y\n\n'
    printf '### Prose path only\nSee `no/such/dir/file.py` and `C:\\tmp` for the example.\n**Fix**: z\n'
  } > "$1/GOTCHAS.md"
}

CASE="gotcha-prune: archives a resolved entry and one whose Paths globs all match nothing; keeps live and prose-only entries"
d="$ROOT_TMP/mem-g1"; mkdir -p "$d"; mem_gotchas "$d"
out="$(bash "$GOTCHA_PRUNE" --file "$d/GOTCHAS.md" --root "$d" 2>&1)"
assert_match "$out" 'pruned: 2 entries'
src="$(cat "$d/GOTCHAS.md")"
assert_no_match "$src" '### Resolved one'
assert_no_match "$src" '### Dead paths'
assert_match "$src" '### Live paths'
assert_match "$src" '### Prose path only'

CASE="gotcha-prune: the archive keeps an index line per title and the full entry; a re-run is a no-op"
arch="$(cat "$d/GOTCHAS.archive.md")"
[ "$(printf '%s\n' "$arch" | grep -c '^### Resolved one$')" = "2" ] || fail "want index line plus entry: $arch"
assert_match "$arch" 'Paths\*\*: `gone/\*\*`'
out="$(bash "$GOTCHA_PRUNE" --file "$d/GOTCHAS.md" --root "$d" 2>&1)"
assert_match "$out" 'nothing to move'
[ "$arch" = "$(cat "$d/GOTCHAS.archive.md")" ] || fail "archive changed on a re-run"

mem_prune_proj() { # <name> <project.json> : scratch project with the over-limit fixtures
  local pd="$ROOT_TMP/memhook-$1"
  mkdir -p "$pd/.claude"; printf '%s' "$2" > "$pd/.claude/project.json"
  mem_decisions "$pd" 4; mem_gotchas "$pd"
  printf '%s' "$pd"
}
mp_run() { env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1" bash "$MP_HOOK" </dev/null; }

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] memory-prune cases: could not resolve an absolute python path on this host"
else
  CASE="memory-prune: off by default -- silent and the files are untouched"
  d="$(mem_prune_proj off '{"pipeline":{}}')"
  cp "$d/DECISIONS.md" "$d/before.md"
  assert_empty "$(mp_run "$d")"
  cmp -s "$d/DECISIONS.md" "$d/before.md" || fail "DECISIONS.md changed while pruning is off"
  d="$(mem_prune_proj offexplicit '{"pipeline":{"memory":{"prune":"off","decisions_max":1}}}')"
  assert_empty "$(mp_run "$d")"
  [ ! -f "$d/DECISIONS.archive.md" ] || fail "archived with prune off"

  CASE="memory-prune: under the limits it is a no-op with no output (decisions only)"
  d="$ROOT_TMP/memhook-under"; mkdir -p "$d/.claude"
  printf '%s' '{"pipeline":{"memory":{"prune":"archive","decisions_max":10,"decisions_days":100000}}}' > "$d/.claude/project.json"
  mem_decisions "$d" 3
  assert_empty "$(mp_run "$d")"
  [ ! -f "$d/DECISIONS.archive.md" ] || fail "archived under the limits"

  CASE="memory-prune: over the limit it moves the oldest and reports it as a systemMessage"
  d="$(mem_prune_proj over '{"pipeline":{"memory":{"prune":"archive","decisions_max":2,"decisions_days":100000}}}')"
  out="$(mp_run "$d")"
  assert_match "$out" '"systemMessage": "memory-prune: moved'
  assert_match "$out" 'DECISIONS.archive.md'
  [ "$(grep -c '^## [0-9]' "$d/DECISIONS.md")" = "2" ] || fail "source should keep the newest 2"
  assert_match "$(cat "$d/DECISIONS.archive.md")" 'ancient call'

  CASE="memory-prune: a resolved gotcha is archived, a prose-only missing path stays"
  assert_match "$out" 'GOTCHAS'
  assert_no_match "$(cat "$d/GOTCHAS.md")" '### Resolved one'
  assert_match "$(cat "$d/GOTCHAS.md")" '### Prose path only'

  CASE="memory-prune: a second run is idempotent and silent"
  assert_empty "$(mp_run "$d")"

  CASE="memory-prune: the decisions_days limit alone triggers the move"
  d="$ROOT_TMP/memhook-days"; mkdir -p "$d/.claude"
  printf '%s' '{"pipeline":{"memory":{"prune":"archive","decisions_max":100,"decisions_days":30}}}' > "$d/.claude/project.json"
  mem_decisions "$d" 1
  assert_match "$(mp_run "$d")" 'ancient call\|DECISIONS'
  assert_match "$(cat "$d/DECISIONS.archive.md")" 'ancient call'
fi

# ── gotcha-inject.sh: scoped gotchas when a file is about to be edited ──────
GI_HOOK="$PLUGIN_ROOT/scripts/hooks/gotcha-inject.sh"
GI_ON='{"pipeline":{"gotchas":{"inject":true}}}'
gi_proj() { # <name> [project.json body]
  local d="$ROOT_TMP/gi-$1"
  mkdir -p "$d/.claude" "$d/src"
  printf '%s' "${2:-$GI_ON}" > "$d/.claude/project.json"
  cat > "$d/GOTCHAS.md" <<'GOTCHAS_EOF'
# GOTCHAS.md

## Database

### Migrations lock the table
**Added**: 2026-01-01
**Why**: DDL takes a lock.
**Fix**: Run migrations off-peak.
**Paths**: migrations/*.sql

### Config loader caches
Reload needs a restart. See `src/config.py` before touching it.
**Fix**: Restart the worker after a config edit.

### Cache layer
The body names `lib/cache/` and nothing else, with no fix line at all.

### One more db thing
**Fix**: Four.
**Paths**: db/**

### Third db thing
**Fix**: Five.
**Paths**: db/**

### Fourth db thing
**Fix**: Six.
**Paths**: db/**

### Fifth db thing
**Fix**: Seven.
**Paths**: db/**
GOTCHAS_EOF
  printf '%s' "$d"
}
gi_run() { # <dir> <file_path> [session_id]
  local payload
  payload="$(printf '{"session_id":"%s","tool_name":"Edit","tool_input":{"file_path":"%s"}}' "${3:-s1}" "$2")"
  env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1" bash "$GI_HOOK" <<<"$payload"
}

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] gotcha-inject cases: could not resolve an absolute python path on this host"
else
  CASE="gotcha-inject: silent when pipeline.gotchas.inject is unset"
  d="$(gi_proj unset '{"pipeline":{}}')"
  assert_empty "$(gi_run "$d" "$d/migrations/x.sql")"

  CASE="gotcha-inject: silent for a file no entry covers"
  d="$(gi_proj unmatched)"
  assert_empty "$(gi_run "$d" "$d/docs/readme.md")"

  CASE="gotcha-inject: injects by a **Paths** glob, with the title and Fix line"
  d="$(gi_proj paths)"
  out="$(gi_run "$d" "$d/migrations/001.sql")"
  assert_match "$out" '"hookEventName": "PreToolUse"'
  assert_match "$out" 'Migrations lock the table'
  assert_match "$out" 'Fix: Run migrations off-peak'

  CASE="gotcha-inject: injects by a backticked repo path, backslashes normalised"
  d="$(gi_proj ticks)"
  assert_match "$(gi_run "$d" "$d/src/config.py")" 'Config loader caches'
  assert_match "$(gi_run "$d" 'src\\config.py' s2)" 'Config loader caches'

  CASE="gotcha-inject: an entry with no Fix line shows its body"
  d="$(gi_proj nofix)"
  assert_match "$(gi_run "$d" "$d/lib/cache/store.py")" 'no fix line at all'

  CASE="gotcha-inject: each entry is injected once per session"
  d="$(gi_proj once)"
  assert_match "$(gi_run "$d" "$d/migrations/001.sql")" 'Migrations lock the table'
  assert_empty "$(gi_run "$d" "$d/migrations/002.sql")"
  [ -f "$d/.claude/.gotcha-seen" ] || fail ".gotcha-seen not written"

  CASE="gotcha-inject: a new session id injects again"
  assert_match "$(gi_run "$d" "$d/migrations/001.sql" other-session)" 'Migrations lock the table'

  CASE="gotcha-inject: removing .gotcha-seen (a compaction) injects again"
  rm -f "$d/.claude/.gotcha-seen"
  assert_match "$(gi_run "$d" "$d/migrations/001.sql" other-session)" 'Migrations lock the table'

  CASE="gotcha-inject: caps at three entries, the rest on the next call"
  d="$(gi_proj cap)"
  out="$(gi_run "$d" "$d/db/a.sql")"
  [ "$(printf '%s' "$out" | grep -o 'db thing' | wc -l | tr -d ' ')" = "3" ] || fail "expected three entries, got: $out"
  assert_match "$(gi_run "$d" "$d/db/a.sql")" 'Fifth db thing'

  CASE="gotcha-inject: malformed stdin fails open"
  d="$(gi_proj bad)"
  assert_empty "$(env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" HOME="$d" bash "$GI_HOOK" <<<'{"inject": true not json')"
  assert_empty "$(env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" HOME="$d" bash "$GI_HOOK" <<<'')"

  CASE="gotcha-inject: reseed-context.sh clears .gotcha-seen"
  d="$(gi_proj reseed)"
  gi_run "$d" "$d/migrations/001.sql" >/dev/null
  printf '{"source":"compact","hook_event_name":"SessionStart"}' | env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$d" HOME="$d" bash "$PLUGIN_ROOT/scripts/hooks/reseed-context.sh" >/dev/null 2>&1
  [ ! -f "$d/.claude/.gotcha-seen" ] || fail ".gotcha-seen survived a compaction"
  ok
fi

# ── handoff-state.sh + handoff-refresh.sh: a regenerated .claude/HANDOFF.md ──
HS="$PLUGIN_ROOT/scripts/handoff-state.sh"
HR_HOOK="$PLUGIN_ROOT/scripts/hooks/handoff-refresh.sh"
ho_proj() { # <name> [git]
  local d="$ROOT_TMP/ho-$1"
  mkdir -p "$d/.claude/pipeline/demo"
  printf '%s' '{}' > "$d/.claude/project.json"
  printf '{"status":"in_progress","feature_slug":"demo","stage":"implement","updated_at":"2020-01-01T00:00:00Z"}' > "$d/.claude/pipeline/demo/run.json"
  printf '# TASKS.md\n\n- [ ] first open row\n- [~] the active row\n- [x] done row\n' > "$d/TASKS.md"
  printf '# DECISIONS.md\n\n## 2026-11-01 — old one\n- **slug:** a\n\n## 2026-11-02 — /slash-led title stays verbatim\n- **slug:** a\n' > "$d/DECISIONS.md"
  if [ "${2:-}" = "git" ]; then
    git -C "$d" init -q -b main >/dev/null 2>&1
    git -C "$d" -c user.email=t@t -c user.name=t add -A >/dev/null 2>&1
    git -C "$d" -c user.email=t@t -c user.name=t commit -qm "first commit" >/dev/null 2>&1
  fi
  printf '%s' "$d"
}
ho_hs() { env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1" bash "$HS" --root "$1"; }
ho_hs_args() { local p="$1"; shift; env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$p" HOME="$p" bash "$HS" "$@"; }
ho_hook() { env BRAINSTORM_PYTHON="$REAL_PY_ABS" CLAUDE_PROJECT_DIR="$1" HOME="$1" bash "$HR_HOOK" </dev/null; }

if [ -z "$REAL_PY_ABS" ]; then
  echo "[skip] handoff cases: could not resolve an absolute python path on this host"
else
  CASE="handoff-state: writes the snapshot from durable state"
  d="$(ho_proj snap git)"
  ho_hs "$d" >/dev/null
  h="$(cat "$d/.claude/HANDOFF.md")"
  assert_match "$h" 'branch: main'
  assert_match "$h" 'first commit'
  assert_match "$h" 'demo stage implement, quiet [0-9]*m'
  assert_match "$h" '1 open, 1 in progress, 1 done'
  assert_match "$h" 'the active row'
  assert_match "$h" 'Read .claude/HANDOFF.md. In flight: demo'

  CASE="handoff-state: a /-leading DECISIONS title appears verbatim"
  assert_match "$h" '/slash-led title stays verbatim'

  CASE="handoff-state: a git failure degrades to n/a"
  d="$(ho_proj nogit)"
  ho_hs "$d" >/dev/null
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'branch: n/a'
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'commits: n/a'

  CASE="handoff-state: a missing TASKS.md degrades to n/a"
  d="$(ho_proj bare)"; rm -f "$d/TASKS.md" "$d/DECISIONS.md"
  ho_hs "$d" >/dev/null
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'TASKS.md: n/a'

  CASE="handoff-state: the file never exceeds 60 lines"
  d="$(ho_proj cap git)"
  for i in $(seq 1 30); do printf '%s\n' "- [~] in progress row $i" >> "$d/TASKS.md"; done
  for i in $(seq 1 12); do mkdir -p "$d/.claude/pipeline/r$i"; printf '{"status":"in_progress","feature_slug":"r%s","stage":"implement"}' "$i" > "$d/.claude/pipeline/r$i/run.json"; done
  ho_hs "$d" >/dev/null
  [ "$(wc -l < "$d/.claude/HANDOFF.md" | tr -d ' ')" -le 60 ] || fail "HANDOFF.md over 60 lines"
  ok

  CASE="handoff-state: --help prints usage and writes nothing"
  d="$(ho_proj help)"
  hout="$(ho_hs_args "$d" --help)"
  assert_match "$hout" 'Usage:'
  [ ! -e "$d/.claude/HANDOFF.md" ] || fail "--help wrote HANDOFF.md"
  ok

  CASE="handoff-state: no temp file is left behind"
  [ ! -f "$d/.claude/HANDOFF.md.tmp" ] || fail "temp file left behind"
  ok

  CASE="handoff-refresh: writes the file and signature when missing"
  d="$(ho_proj hook git)"
  assert_empty "$(ho_hook "$d")"
  [ -f "$d/.claude/HANDOFF.md" ] && [ -f "$d/.claude/.handoff-sig" ] || fail "HANDOFF.md or .handoff-sig missing"
  ok

  CASE="handoff-refresh: unchanged when nothing moved"
  printf 'SENTINEL-EDIT\n' >> "$d/.claude/HANDOFF.md"
  assert_empty "$(ho_hook "$d")"
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'SENTINEL-EDIT'

  CASE="handoff-refresh: regenerated when an input changed"
  printf -- '- [~] brand new active row\n' >> "$d/TASKS.md"
  assert_empty "$(ho_hook "$d")"
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'brand new active row'
  assert_no_match "$(cat "$d/.claude/HANDOFF.md")" 'SENTINEL-EDIT'

  CASE="handoff-refresh: regenerated when DECISIONS.md changed"
  printf '\n## 2026-11-03 — freshly added decision\n- **slug:** a\n' >> "$d/DECISIONS.md"
  assert_empty "$(ho_hook "$d")"
  assert_match "$(cat "$d/.claude/HANDOFF.md")" 'freshly added decision'

  CASE="handoff-refresh: regenerated when HANDOFF.md is missing"
  rm -f "$d/.claude/HANDOFF.md"
  assert_empty "$(ho_hook "$d")"
  [ -f "$d/.claude/HANDOFF.md" ] || fail "not regenerated"
  ok

  CASE="handoff-refresh: pipeline.handoff.refresh false turns it off"
  d="$(ho_proj off git)"
  printf '%s' '{"pipeline":{"handoff":{"refresh":false}}}' > "$d/.claude/project.json"
  assert_empty "$(ho_hook "$d")"
  [ ! -f "$d/.claude/HANDOFF.md" ] || fail "wrote HANDOFF.md while disabled"
  ok

  CASE="handoff-refresh: silent in a repo with no toolkit state"
  d="$ROOT_TMP/ho-empty"; mkdir -p "$d"
  assert_empty "$(ho_hook "$d")"
  [ ! -e "$d/.claude" ] || fail "created .claude in an unrelated repo"
  ok
fi

# ── parallel orchestration CLIs (lease.sh, lanes.sh, merge-queue.sh,
#    runner.sh): their own harness, run here so CI covers them too ─────────
bash "$PLUGIN_ROOT/scripts/ci/test-parallel.sh"

echo
echo "test-hooks.sh: all cases ok"
