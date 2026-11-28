# Skill-audit mining scripts

Maintainer tools behind `docs/plans/skill-audit-2026-11-27.md`. They live under `docs/`, so
`setup.sh` never ships them. Re-run them to re-measure how often skills and `/sdlc` stage
templates are actually opened.

Invoke each as `bash scripts/py.sh docs/plans/skill-audit-mining/<script>.py <args>` from the
repo root, never a bare `python3` (on Windows that name is the Microsoft Store stub). Pass real
Windows paths or repo-relative paths, never a Git Bash `/tmp` path, which Windows Python resolves
to a different directory. On WSL, pass the `/home/<user>/.claude/projects` path directly.

| Script | Input | Output |
|---|---|---|
| `mine.py <projects_dir> <out.json>` | a Claude Code `projects` directory of `*.jsonl` transcripts | per-skill launches (Skill tool plus `<command-name>` markers) and per-file opens, as JSON |
| `mine2.py <projects_dir>` | the same directory | for sessions that launched a toolkit skill, which of its `templates/` and `references/` files the main thread opened, with sub-agent reads counted apart |
| `runjson_writers.py <projects_dir>` | the same directory | which tool (Write, Edit, Bash) wrote `.claude/pipeline/*/run.json` |
| `flow_coverage.py <pipeline_dir>` | a project's `.claude/pipeline` directory | how many `stage-outputs/validate.json` files carry a non-empty `data.flow`, split by whether the run had a plan |

Transcripts are opened with `encoding='utf-8', errors='replace'`. On Windows the transcripts are
under `C:\Users\<you>\.claude\projects`; on WSL under `~/.claude/projects`.
