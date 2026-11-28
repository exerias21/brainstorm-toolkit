#!/usr/bin/env bash
# brainstorm-toolkit — PostToolUse(Bash) hook: put the stage contract in context when
# an /sdlc run enters a stage.
#
# The skill says `Read skills/sdlc/templates/<x>.md now` at each stage. On audited runs
# the model skipped those reads, and nothing detected it. This hook is the deterministic
# layer behind that prose: when a Bash command touches a pipeline envelope's run.json and
# the envelope's `stage` has changed, it injects the stage's template BODY as
# additionalContext, once per stage per envelope. A body, not a pointer: a pointer is
# exactly what gets skipped. See docs/ENFORCEMENT.md.
#
# INERT unless .claude/project.json sets pipeline.stage_templates to "inject". Claude only
# (Copilot and Codex follow the skill's own Read pointers).
#
# Never reads the transcript: compaction rewrites it, so "already read" would be stale.
# Instead each envelope dir carries a `.stage-seen` file; reseed-context.sh deletes it
# after a compact/clear so the next stage write injects again.
#
# Fails open: every no-op path exits 0 with no output.
set -u
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

# Fast exit on the raw payload, before any interpreter is resolved: an ordinary Bash call
# costs one grep. `.claude/pipeline` matches either slash (JSON escapes a backslash).
printf '%s' "$input" | grep -Eq '\.claude(/|\\+)pipeline' 2>/dev/null || exit 0
printf '%s' "$input" | grep -q 'run\.json' 2>/dev/null || exit 0

PROJ="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$PROJ" ]; then
  if _gr="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$_gr" ]; then PROJ="$_gr"; else PROJ="$PWD"; fi
fi
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || exit 0
# shellcheck source=./_pyresolve.sh
. "$HOOK_DIR/_pyresolve.sh"
PY="$(hooks_resolve_python "$PROJ")" || PY=""
[ -n "$PY" ] || exit 0

HOOK_INPUT="$input" "$PY" - "$PROJ" "$HOOK_DIR/../../skills/sdlc/templates" "${HOME:-}" <<'PY' || true
import glob, json, os, sys

proj, plugin_templates, home = sys.argv[1], sys.argv[2], sys.argv[3]
BUDGET = 9000  # bytes of template body per event; hook context past ~10,000 chars is spilled to a file

# stage -> templates, in injection order. Keys are the canonical stage names plus the
# tolerated `handoff`; scripts/ci/check_contracts.py checks every key and every file.
# BEGIN stage-template table
TABLE = {
    "sanity-check": ["stage-1.5-sanity-check.md"],
    "decompose": ["stage-2a-decompose.md"],
    "implement": ["stage-2-gate.md", "stage-2-implement.md"],
    "converge": ["stage-2c-converge.md"],
    "generate-evals": ["stage-3-evals.md"],
    "validate": ["stage-5-validate.md", "fix-loop.md"],
    "review": ["stage-5.7-review-fix.md"],
    "review-fix": ["stage-5.7-review-fix.md"],
    "handoff": ["stage-6-handoff.md"],
}
# END stage-template table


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
if not isinstance(inp, dict) or inp.get("tool_name") != "Bash":
    sys.exit(0)

cfg = load(os.path.join(proj, ".claude", "project.json"))
if not isinstance(cfg, dict):
    sys.exit(0)
pipe = cfg.get("pipeline") if isinstance(cfg.get("pipeline"), dict) else {}
if pipe.get("stage_templates") != "inject":
    sys.exit(0)
review_on = isinstance(pipe.get("review_fix"), dict) and pipe["review_fix"].get("enabled") is True
ev = cfg.get("eval") if isinstance(cfg.get("eval"), dict) else {}
evals_on = bool(ev.get("runner"))

bases = [
    plugin_templates,
    os.path.join(proj, ".claude", "skills", "sdlc", "templates"),
    os.path.join(home, ".claude", "skills", "sdlc", "templates") if home else "",
]
bases = [b for b in bases if b]


def find(name):
    for b in bases:
        p = os.path.join(b, name)
        if os.path.isfile(p):
            return p
    return None


def body_of(path, room):
    """The template text, cut at the last ##/### heading that fits in `room` bytes."""
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read().replace("\r\n", "\n").replace("\r", "\n")
    except Exception:
        return None
    raw = text.encode("utf-8")
    if len(raw) <= room:
        return text
    head = raw[: max(room, 0)].decode("utf-8", errors="ignore")
    cut = max(head.rfind("\n## "), head.rfind("\n### "))
    if cut <= 0:
        cut = head.rfind("\n")
    head = head[:cut] if cut > 0 else ""
    return head.rstrip("\n") + f"\n(truncated - Read {path} for the rest)"


parts, updates, seen_paths = [], [], set()
used = 0
for env in sorted(glob.glob(os.path.join(proj, ".claude", "pipeline", "*", "run.json"))):
    data = load(env)
    if not isinstance(data, dict) or data.get("status") != "in_progress":
        continue
    stage = str(data.get("stage") or "").replace("\r", "").strip()
    if not stage:
        continue
    env_dir = os.path.dirname(env)
    seen_file = os.path.join(env_dir, ".stage-seen")
    try:
        with open(seen_file, encoding="utf-8") as fh:
            seen = fh.read().replace("\r", "").strip()
    except Exception:
        seen = ""
    if seen == stage:
        continue
    names = list(TABLE.get(stage, []))
    if stage in ("review", "review-fix") and not review_on:
        names = []
    if stage == "generate-evals" and not evals_on:
        names = []
    paths = [p for p in (find(n) for n in names) if p]
    if not paths:
        continue
    slug = str(data.get("feature_slug") or data.get("slug") or os.path.basename(env_dir))
    chunks = []
    for p in paths:
        if p in seen_paths:
            continue
        seen_paths.add(p)
        room = BUDGET - used
        if room < 400:
            chunks.append(f"(not inlined - Read {p})")
            continue
        body = body_of(p, room)
        if body is None:
            continue
        used += len(body.encode("utf-8"))
        chunks.append(body)
    if not chunks:
        continue
    parts.append(f"[brainstorm-toolkit stage contract] run {slug} entered stage {stage}:\n\n" + "\n\n".join(chunks))
    updates.append((seen_file, stage))

if not parts:
    sys.exit(0)
for seen_file, stage in updates:
    try:
        with open(seen_file, "w", encoding="utf-8", newline="") as fh:
            fh.write(stage)
    except Exception:
        pass
print(json.dumps({"hookSpecificOutput": {
    "hookEventName": "PostToolUse", "additionalContext": "\n\n".join(parts)}}))
PY
exit 0
