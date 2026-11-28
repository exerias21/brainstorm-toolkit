#!/usr/bin/env bash
# setup-roundtrip.sh — vendor-agnostic smoke test for setup.sh.
#
# Exercises both copy-scripts and no-copy-scripts modes against scratch
# targets in /tmp, plus a --extras target, then asserts every skill registered
# in .claude-plugin/marketplace.json (the core `brainstorm-toolkit` plugin and
# the opt-in `brainstorm-toolkit-extras` plugin) was actually installed by
# setup.sh where it should be, and only where it should be: a default install
# carries the core skills and no extras skill, and a re-run without --extras
# removes the extras skills an earlier --extras run installed.
#
# Designed to run from any CI vendor (GHA, GitLab, Jenkins, CircleCI, …).
# Non-zero exit on any failure.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
ROOT_TMP="/tmp/sdlc-roundtrip-$$"

cleanup() {
  rm -rf "$ROOT_TMP" || true
}
trap cleanup EXIT

# Idempotent: nuke any leftover scratch from a prior run with the same PID
# (vanishingly rare, but cheap insurance).
rm -rf "$ROOT_TMP"
mkdir -p "$ROOT_TMP/copy" "$ROOT_TMP/no-copy" "$ROOT_TMP/extras"

echo "[setup-roundtrip] plugin root: $PLUGIN_ROOT"
echo "[setup-roundtrip] scratch:     $ROOT_TMP"
echo

# 1. Standard install: copy scripts/, both tools. No --extras: this is the target the
#    "extras must not leak into a default install" assertion (3e) checks.
echo "[setup-roundtrip] (1/4) setup.sh --tools both --target $ROOT_TMP/copy"
bash "$PLUGIN_ROOT/setup.sh" --target "$ROOT_TMP/copy" --tools both >/dev/null

# 2. Plugin-resident install: --no-copy-scripts, both tools.
echo "[setup-roundtrip] (2/4) setup.sh --tools both --no-copy-scripts --target $ROOT_TMP/no-copy"
bash "$PLUGIN_ROOT/setup.sh" --target "$ROOT_TMP/no-copy" --tools both --no-copy-scripts >/dev/null

# 2b. --extras install: proves the flag lands extras/skills/* skills, overlays included.
echo "[setup-roundtrip] (2b) setup.sh --tools all --extras --target $ROOT_TMP/extras"
bash "$PLUGIN_ROOT/setup.sh" --target "$ROOT_TMP/extras" --tools all --extras >/dev/null

# 3. Marketplace assertion: every entry in the `brainstorm-toolkit` plugin's `skills` list
#    must have produced a `.claude/skills/<name>/SKILL.md` in the copy target.
#
# The plugin is resolved BY NAME below, never by position (`data["plugins"][0]`): the second
# plugin (`brainstorm-toolkit-extras`) in the same marketplace.json would otherwise mean
# positional indexing silently checks the wrong plugin the moment ordering changes.
echo "[setup-roundtrip] (3/4) marketplace assertion"

MARKETPLACE="$PLUGIN_ROOT/.claude-plugin/marketplace.json"
if [[ ! -f "$MARKETPLACE" ]]; then
  echo "[setup-roundtrip] FAIL: marketplace.json not found at $MARKETPLACE" >&2
  exit 1
fi

# Extract skill paths with Python -- avoids a jq dependency. Resolve the interpreter
# through scripts/py.sh rather than naming `python3`: on Windows that name is often the
# Store stub, which resolves but exits nonzero, and this step then failed locally while
# passing on Linux CI.
PY="$(bash "$PLUGIN_ROOT/scripts/py.sh" --print)" || { echo "[setup-roundtrip] FAIL: no working Python" >&2; exit 1; }

skill_names_for_plugin() {
  # skill_names_for_plugin <plugin-name> -- print one basename per line, or nothing if the
  # plugin isn't registered. Windows Python emits CRLF, so every caller pipes this through
  # `tr -d '\r'` -- a bare CR on a line breaks every path but the last, the same bug the
  # original SKILL_NAMES extraction below already guards against.
  "$PY" -c '
import json, sys, pathlib
data = json.loads(pathlib.Path(sys.argv[1]).read_text())
name = sys.argv[2]
for plugin in data["plugins"]:
    if plugin.get("name") == name:
        for p in plugin.get("skills", []):
            print(pathlib.PurePosixPath(p).name)
        break
' "$MARKETPLACE" "$1"
}

plugin_source_for() {
  # plugin_source_for <plugin-name> -- print the plugin's `source` (e.g. "./" or "./extras"),
  # or nothing if it isn't registered. The extras plugin has its own plugin root, so its
  # `skills` entries resolve against `./extras`, never the repo root -- don't hardcode the join.
  "$PY" -c '
import json, sys, pathlib
data = json.loads(pathlib.Path(sys.argv[1]).read_text())
for plugin in data["plugins"]:
    if plugin.get("name") == sys.argv[2]:
        print(plugin.get("source", ""))
        break
' "$MARKETPLACE" "$1"
}

SKILL_NAMES="$(skill_names_for_plugin brainstorm-toolkit | tr -d '\r')"
EXTRAS_SKILL_NAMES="$(skill_names_for_plugin brainstorm-toolkit-extras | tr -d '\r')"
EXTRAS_SOURCE="$(plugin_source_for brainstorm-toolkit-extras | tr -d '\r')"
EXTRAS_SOURCE="${EXTRAS_SOURCE:-./extras}"
EXTRAS_ROOT="$PLUGIN_ROOT/${EXTRAS_SOURCE#./}"
EXTRAS_ROOT="${EXTRAS_ROOT%/}"

missing=0
for name in $SKILL_NAMES; do
  installed="$ROOT_TMP/copy/.claude/skills/$name/SKILL.md"
  if [[ ! -f "$installed" ]]; then
    echo "[setup-roundtrip] FAIL: marketplace skill '$name' not installed at $installed" >&2
    missing=$((missing + 1))
  fi
done

if [[ "$missing" -gt 0 ]]; then
  echo "[setup-roundtrip] FAIL: $missing marketplace skill(s) missing from install" >&2
  exit 1
fi

echo "[setup-roundtrip] OK: all $(echo "$SKILL_NAMES" | wc -w | tr -d ' ') marketplace skills installed."

# 3b. Reverse marketplace assertion: every skills/*/SKILL.md directory must be
#     named in marketplace.json's `brainstorm-toolkit` plugin skills list. Nothing else
#     catches this today -- validate_skills.py only checks *agent* registration, and the
#     forward check above only proves a REGISTERED skill installs, never that a skill
#     DIRECTORY got registered in the first place.
echo "[setup-roundtrip] (3b) reverse marketplace registration assertion (core)"

unregistered=0
for skill_dir in "$PLUGIN_ROOT"/skills/*/; do
  [[ -f "${skill_dir}SKILL.md" ]] || continue
  dir_name="$(basename "$skill_dir")"
  if ! printf '%s\n' "$SKILL_NAMES" | grep -qx "$dir_name"; then
    echo "[setup-roundtrip] FAIL: skills/$dir_name/SKILL.md exists but is not registered in $MARKETPLACE" >&2
    unregistered=$((unregistered + 1))
  fi
done

if [[ "$unregistered" -gt 0 ]]; then
  echo "[setup-roundtrip] FAIL: $unregistered skill dir(s) exist under skills/ but are not registered in marketplace.json" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: every skills/*/SKILL.md is registered in marketplace.json."

# 3c. Reverse registration for the extras plugin, resolved against the plugin's own `source`.
echo "[setup-roundtrip] (3c) reverse marketplace registration assertion (extras)"

extras_unregistered=0
for skill_dir in "$EXTRAS_ROOT"/skills/*/; do
  [[ -f "${skill_dir}SKILL.md" ]] || continue
  dir_name="$(basename "$skill_dir")"
  if ! printf '%s\n' "$EXTRAS_SKILL_NAMES" | grep -qx "$dir_name"; then
    echo "[setup-roundtrip] FAIL: extras/skills/$dir_name/SKILL.md exists but is not registered in $MARKETPLACE" >&2
    extras_unregistered=$((extras_unregistered + 1))
  fi
done

if [[ "$extras_unregistered" -gt 0 ]]; then
  echo "[setup-roundtrip] FAIL: $extras_unregistered extras skill dir(s) not registered in marketplace.json" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: every extras/skills/*/SKILL.md is registered in marketplace.json."

# 3d. Forward: every registered extras skill lands under the --extras target from (2b), in all
#     three tool trees, and an extras skill that has an overlay installs the overlay.
echo "[setup-roundtrip] (3d) extras forward install assertion (--extras target)"

extras_missing=0
for name in $EXTRAS_SKILL_NAMES; do
  for tree in .claude .github .agents; do
    installed="$ROOT_TMP/extras/$tree/skills/$name/SKILL.md"
    if [[ ! -f "$installed" ]]; then
      echo "[setup-roundtrip] FAIL: extras skill '$name' not installed at $installed (--extras)" >&2
      extras_missing=$((extras_missing + 1))
    fi
  done
done

if [[ "$extras_missing" -gt 0 ]]; then
  echo "[setup-roundtrip] FAIL: $extras_missing extras skill install(s) missing from --extras install" >&2
  exit 1
fi
for overlay_dir in "$EXTRAS_ROOT"/copilot/skills/*/; do
  [[ -f "${overlay_dir}SKILL.md" ]] || continue
  name="$(basename "$overlay_dir")"
  # The overlay is the only copy that routes to `copilot` alone, so that line proves which won.
  if ! grep -q 'brainstorm-toolkit-applies-to: copilot$' "$ROOT_TMP/extras/.github/skills/$name/SKILL.md"; then
    echo "[setup-roundtrip] FAIL: extras overlay for '$name' did not install into .github/skills" >&2
    exit 1
  fi
done
echo "[setup-roundtrip] OK: --extras install lands every registered extras skill (overlays included)."

# 3e. Negative: a DEFAULT install (no --extras) lands no extras skill, and exactly the core ones.
echo "[setup-roundtrip] (3e) default install must not land extras skills"

leaked=0
for name in $EXTRAS_SKILL_NAMES; do
  for tree in .claude .github .agents; do
    leaked_path="$ROOT_TMP/copy/$tree/skills/$name/SKILL.md"
    if [[ -f "$leaked_path" ]]; then
      echo "[setup-roundtrip] FAIL: extras skill '$name' installed WITHOUT --extras at $leaked_path" >&2
      leaked=$((leaked + 1))
    fi
  done
done

if [[ "$leaked" -gt 0 ]]; then
  echo "[setup-roundtrip] FAIL: $leaked extras skill(s) leaked into a default (no --extras) install" >&2
  exit 1
fi
core_count="$(find "$ROOT_TMP/copy/.claude/skills" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
core_expected="$(echo "$SKILL_NAMES" | wc -w | tr -d ' ')"
if [[ "$core_count" != "$core_expected" ]]; then
  echo "[setup-roundtrip] FAIL: default install has $core_count skill dir(s), marketplace lists $core_expected" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: default install carries the $core_count core skills and zero extras skills."

# 3f. Re-run without --extras over the --extras target: the extras skills it installed go away,
#     a skill of the consumer's own (including one that shares an extras name) is left alone,
#     and the core skills stay.
echo "[setup-roundtrip] (3f) re-run without --extras removes the extras skills"
mkdir -p "$ROOT_TMP/extras/.claude/skills/my-own-skill"
printf -- '---\nname: my-own-skill\ndescription: mine\n---\n' > "$ROOT_TMP/extras/.claude/skills/my-own-skill/SKILL.md"
own_extras_name="$(printf '%s\n' $EXTRAS_SKILL_NAMES | head -n 1)"
printf -- '---\nname: %s\ndescription: consumer-owned\n---\n' "$own_extras_name" > "$ROOT_TMP/extras/.claude/skills/$own_extras_name/SKILL.md"
bash "$PLUGIN_ROOT/setup.sh" --target "$ROOT_TMP/extras" --tools all >/dev/null
for name in $EXTRAS_SKILL_NAMES; do
  [[ "$name" == "$own_extras_name" ]] && continue
  for tree in .claude .github .agents; do
    if [[ -e "$ROOT_TMP/extras/$tree/skills/$name" ]]; then
      echo "[setup-roundtrip] FAIL: extras skill '$name' survived a re-run without --extras ($tree)" >&2
      exit 1
    fi
  done
done
if [[ ! -f "$ROOT_TMP/extras/.claude/skills/$own_extras_name/SKILL.md" ]]; then
  echo "[setup-roundtrip] FAIL: a consumer-owned skill named '$own_extras_name' was removed" >&2
  exit 1
fi
if [[ ! -f "$ROOT_TMP/extras/.claude/skills/my-own-skill/SKILL.md" ]]; then
  echo "[setup-roundtrip] FAIL: an unrelated consumer skill was removed" >&2
  exit 1
fi
for name in $SKILL_NAMES; do
  if [[ ! -f "$ROOT_TMP/extras/.claude/skills/$name/SKILL.md" ]]; then
    echo "[setup-roundtrip] FAIL: core skill '$name' lost on the no-extras re-run" >&2
    exit 1
  fi
done
echo "[setup-roundtrip] OK: a re-run without --extras removed the extras skills and kept core and consumer skills."

# 4. Stop-gate hook timeout assertion: stop-gate.sh runs the project's test.unit
#    suite inline (up to 300s by its own internal default) before deciding whether
#    to block. A Stop hook entry with no timeout, or a too-short one, falls back to
#    (or hits) the host's shorter default and the gate fails OPEN on a slow suite --
#    the exact bug this asserts against regressing. Checked in the copy-scripts
#    Claude settings.json produced by step (1) above.
echo "[setup-roundtrip] (4/4) stop-gate hook timeout assertion"
STOP_GATE_SETTINGS="$ROOT_TMP/copy/.claude/settings.json"
if [[ ! -f "$STOP_GATE_SETTINGS" ]]; then
  echo "[setup-roundtrip] FAIL: $STOP_GATE_SETTINGS not found" >&2
  exit 1
fi
STOP_GATE_TIMEOUT="$("$PY" -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in data.get("hooks", {}).get("Stop", []):
    for h in entry.get("hooks", []) or []:
        if "stop-gate.sh" in (h.get("command") or ""):
            print(h.get("timeout", ""))
' "$STOP_GATE_SETTINGS" | tr -d '\r')"
if [[ -z "$STOP_GATE_TIMEOUT" ]]; then
  echo "[setup-roundtrip] FAIL: stop-gate Stop hook has no timeout set in $STOP_GATE_SETTINGS (fails open on a slow test suite)" >&2
  exit 1
fi
if [[ "$STOP_GATE_TIMEOUT" -lt 300 ]]; then
  echo "[setup-roundtrip] FAIL: stop-gate Stop hook timeout is ${STOP_GATE_TIMEOUT}s, want >= 300s" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: stop-gate Stop hook timeout is ${STOP_GATE_TIMEOUT}s (>= 300s)"

# The stage-template PostToolUse hook must be wired with matcher Bash and timeout 10.
ST_ROW="$("$PY" -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in data.get("hooks", {}).get("PostToolUse", []):
    for h in entry.get("hooks", []) or []:
        if "stage-template.sh" in (h.get("command") or ""):
            print(entry.get("matcher", ""), h.get("timeout", ""))
' "$STOP_GATE_SETTINGS" | tr -d '')"
if [[ "$ST_ROW" != "Bash 10" ]]; then
  echo "[setup-roundtrip] FAIL: stage-template PostToolUse hook not wired as 'Bash 10' in $STOP_GATE_SETTINGS (got: '${ST_ROW}')" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: stage-template PostToolUse hook wired (matcher Bash, timeout 10)"

# The memory-prune Stop hook must be wired with a timeout (inert until pipeline.memory.prune is "archive").
MP_TIMEOUT="$("$PY" -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in data.get("hooks", {}).get("Stop", []):
    for h in entry.get("hooks", []) or []:
        if "memory-prune.sh" in (h.get("command") or ""):
            print(h.get("timeout", ""))
' "$STOP_GATE_SETTINGS" | tr -d '\r')"
if [[ "$MP_TIMEOUT" != "10" ]]; then
  echo "[setup-roundtrip] FAIL: memory-prune Stop hook not wired with timeout 10 in $STOP_GATE_SETTINGS (got: '${MP_TIMEOUT}')" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: memory-prune Stop hook wired (timeout 10)"

# The handoff-refresh Stop hook is on by default and must be wired with a timeout.
HR_TIMEOUT="$("$PY" -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in data.get("hooks", {}).get("Stop", []):
    for h in entry.get("hooks", []) or []:
        if "handoff-refresh.sh" in (h.get("command") or ""):
            print(h.get("timeout", ""))
' "$STOP_GATE_SETTINGS" | tr -d '')"
if [[ "$HR_TIMEOUT" != "10" ]]; then
  echo "[setup-roundtrip] FAIL: handoff-refresh Stop hook not wired with timeout 10 in $STOP_GATE_SETTINGS (got: '${HR_TIMEOUT}')" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: handoff-refresh Stop hook wired (timeout 10)"

# The gotcha-inject hook must be a PreToolUse hook with matcher Edit|Write and timeout 10.
GI_ROW="$("$PY" -c '
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for entry in data.get("hooks", {}).get("PreToolUse", []):
    for h in entry.get("hooks", []) or []:
        if "gotcha-inject.sh" in (h.get("command") or ""):
            print(entry.get("matcher", ""), h.get("timeout", ""))
' "$STOP_GATE_SETTINGS" | tr -d '')"
if [[ "$GI_ROW" != "Edit|Write 10" ]]; then
  echo "[setup-roundtrip] FAIL: gotcha-inject PreToolUse hook not wired as 'Edit|Write 10' in $STOP_GATE_SETTINGS (got: '${GI_ROW}')" >&2
  exit 1
fi
echo "[setup-roundtrip] OK: gotcha-inject PreToolUse hook wired (matcher Edit|Write, timeout 10)"

# 5. sync-global.sh round trip (the shell-install route, README Option C). HOME is pointed
#    at a scratch dir -- never the real ~/.claude. Run once per JSON backend: jq when
#    present, then the python fallback (BRAINSTORM_NO_JQ=1 forces it).
echo "[setup-roundtrip] (5) sync-global.sh round trip"

SG="$PLUGIN_ROOT/scripts/sync-global.sh"
SG_VERSION="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$PLUGIN_ROOT/.claude-plugin/plugin.json" | head -n 1)"
SG_HOOKS="$(grep -c '"command": "bash' "$PLUGIN_ROOT/hooks/hooks.json")"
SG_SKILLS="$(for d in "$PLUGIN_ROOT"/skills/*/; do basename "$d"; done)"
SG_EXTRAS="$(for d in "$PLUGIN_ROOT"/extras/skills/*/; do if [[ -d "$d" ]]; then basename "$d"; fi; done)"

sg_fail() { echo "[setup-roundtrip] FAIL (sync-global/$SG_MODE): $1" >&2; exit 1; }
sg_count() { grep -c -- "$1" "$2" || true; }
sg_baks() { ls "$H/.claude" | grep -c '^settings\.json\.bak-' || true; }
sg_tree() { (cd "$H" && find . -type f | sort | while read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done); }

sg_round_trip() {
  SG_MODE="$1"
  H="$ROOT_TMP/sg-$SG_MODE/home"
  RT="$H/.claude/brainstorm-toolkit"
  mkdir -p "$H/.claude/skills/my-user-skill" "$H/.claude/agents"
  printf 'user skill\n' > "$H/.claude/skills/my-user-skill/SKILL.md"
  printf 'user agent\n' > "$H/.claude/agents/my-user-agent.md"
  printf '%s\n' '{"theme":"dark","hooks":{"Stop":[{"matcher":"*","hooks":[{"type":"command","command":"echo user-hook"}]}]}}' \
    > "$H/.claude/settings.json"
  sg() { HOME="$H" bash "$SG" "$@"; }

  before="$(sg_tree)"
  sg --dry-run >/dev/null
  [[ "$before" == "$(sg_tree)" ]] || sg_fail "--dry-run wrote something"

  sg >/dev/null
  for s in $SG_SKILLS; do [[ -f "$H/.claude/skills/$s/SKILL.md" ]] || sg_fail "skill $s not installed"; done
  [[ -f "$H/.claude/agents/test-runner.md" ]] || sg_fail "agents not installed"
  [[ -f "$RT/scripts/py.sh" && -f "$RT/scripts/close-tasks.sh" && -f "$RT/scripts/hooks/next-action.sh" ]] || sg_fail "runtime scripts missing"
  [[ -f "$RT/templates/TASKS.md.template" && -f "$RT/.claude-plugin/plugin.json" ]] || sg_fail "runtime templates/plugin.json missing"
  [[ ! -e "$RT/scripts/ci" && ! -e "$RT/scripts/sync-global.sh" ]] || sg_fail "repo-only scripts leaked into the runtime dir"
  [[ "$(sg_count "\"version\": \"$SG_VERSION\"" "$RT/INSTALL.json")" == 1 ]] || sg_fail "INSTALL.json version"
  [[ "$(sg_count 'brainstorm-toolkit/scripts/hooks/' "$H/.claude/settings.json")" == "$SG_HOOKS" ]] || sg_fail "hook count != hooks.json"
  [[ "$(sg_count 'bash \\"\(/\|[A-Za-z]:/\)' "$H/.claude/settings.json")" == "$SG_HOOKS" ]] || sg_fail "a hook path is not absolute+quoted"
  [[ "$(sg_count 'CLAUDE_PLUGIN_ROOT' "$H/.claude/settings.json")" == 0 ]] || sg_fail "unexpanded CLAUDE_PLUGIN_ROOT"
  grep -q '"echo user-hook"' "$H/.claude/settings.json" || sg_fail "user hook lost"
  grep -q '"theme": "dark"' "$H/.claude/settings.json" || sg_fail "unrelated setting lost"
  [[ -f "$H/.claude/skills/my-user-skill/SKILL.md" && -f "$H/.claude/agents/my-user-agent.md" ]] || sg_fail "user skill/agent touched"
  [[ "$(sg_baks)" == 1 ]] || sg_fail "expected exactly 1 settings backup after install"

  sg >/dev/null
  [[ "$(sg_count 'brainstorm-toolkit/scripts/hooks/' "$H/.claude/settings.json")" == "$SG_HOOKS" ]] || sg_fail "re-run duplicated hooks"
  [[ "$(sg_baks)" == 1 ]] || sg_fail "no-op re-run wrote a backup"

  # A hook left by an older checkout is replaced, not duplicated -- and gets its own backup.
  "$PY" -c '
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["hooks"]["Stop"].append({"matcher": "*", "hooks": [{"type": "command", "command": "bash /old/repo/scripts/hooks/next-action.sh"}]})
json.dump(d, open(p, "w"))' "$H/.claude/settings.json"
  sg >/dev/null
  grep -q '/old/repo' "$H/.claude/settings.json" && sg_fail "stale hook survived"
  [[ "$(sg_count 'brainstorm-toolkit/scripts/hooks/' "$H/.claude/settings.json")" == "$SG_HOOKS" ]] || sg_fail "stale replace changed hook count"
  [[ "$(sg_baks)" == 2 ]] || sg_fail "expected 2 distinct backups after the stale replace"

  st="$(sg --status)"
  printf '%s\n' "$st" | grep -q "installed: $SG_VERSION" || sg_fail "--status lacks installed version"
  printf '%s\n' "$st" | grep -q MISSING && sg_fail "--status reports a missing hook"
  [[ "$(printf '%s\n' "$st" | grep -c '^    present')" == "$SG_HOOKS" ]] || sg_fail "--status present count"

  # --extras adds the extras skills; a later run without it drops them again, from the skills
  # dir and from INSTALL.json, while the core skills stay.
  sg --extras >/dev/null
  for s in $SG_EXTRAS; do [[ -f "$H/.claude/skills/$s/SKILL.md" ]] || sg_fail "extras skill $s not installed with --extras"; done
  for s in $SG_EXTRAS; do grep -q "\"$s\"" "$RT/INSTALL.json" || sg_fail "extras skill $s not recorded in INSTALL.json"; done
  sg >/dev/null
  for s in $SG_EXTRAS; do [[ ! -e "$H/.claude/skills/$s" ]] || sg_fail "extras skill $s survived a run without --extras"; done
  for s in $SG_EXTRAS; do if grep -q "\"$s\"" "$RT/INSTALL.json"; then sg_fail "extras skill $s still in INSTALL.json"; fi; done
  for s in $SG_SKILLS; do [[ -f "$H/.claude/skills/$s/SKILL.md" ]] || sg_fail "core skill $s lost on the no-extras run"; done
  sg --extras >/dev/null

  sg --uninstall >/dev/null
  for s in $SG_EXTRAS; do [[ ! -e "$H/.claude/skills/$s" ]] || sg_fail "extras skill $s survived uninstall"; done
  for s in $SG_SKILLS; do [[ ! -e "$H/.claude/skills/$s" ]] || sg_fail "skill $s survived uninstall"; done
  [[ ! -e "$H/.claude/agents/test-runner.md" && ! -e "$RT" ]] || sg_fail "agents/runtime survived uninstall"
  grep -q 'brainstorm-toolkit' "$H/.claude/settings.json" && sg_fail "toolkit hooks survived uninstall"
  grep -q '"echo user-hook"' "$H/.claude/settings.json" || sg_fail "uninstall removed the user hook"
  [[ -f "$H/.claude/skills/my-user-skill/SKILL.md" && -f "$H/.claude/agents/my-user-agent.md" ]] || sg_fail "uninstall removed user skill/agent"
  [[ "$(sg_baks)" == 3 ]] || sg_fail "expected 3 backups after uninstall"
  echo "[setup-roundtrip] OK: sync-global round trip ($SG_MODE)"
}

if command -v jq >/dev/null 2>&1; then sg_round_trip jq; else echo "[setup-roundtrip] note: jq not on PATH -- jq backend not exercised"; fi
BRAINSTORM_NO_JQ=1 sg_round_trip python
