# extras/skills/

A sibling of `skills/`, not a subfolder of it: a second, **opt-in** skill tree shipped as its
own marketplace plugin (`brainstorm-toolkit-extras`) instead of folding into the default
`brainstorm-toolkit` plugin.

## Why a separate tree

A frontmatter `description` is resident in every session, every turn, on all three runtimes,
whether or not the skill ever fires (see `AGENTS.md` rule 4). A usage audit of 2,473 Claude Code
transcripts found six skills launched 0-1 times, and their descriptions were 44% of the listing
every session paid for. They live here instead: a consumer who wants one opts in, and everyone
else stops paying for it.

`extras/skills/*/SKILL.md` descriptions are held to the same 7,500 / 550 / 600 numbers as the
core set, but as their **own**, separately measured set: `check_contracts.py`'s
`description-budget` check never pools the two.

## How it installs

Nothing here installs by default.

- `setup.sh --extras` installs `extras/skills/*` through the same loop as `skills/*` (routing,
  overlays, portable-frontmatter stripping) into the same `.claude/skills/`, `.github/skills/`
  and `.agents/skills/` trees. A re-run **without** the flag removes the extras skills an
  earlier `--extras` run installed (only copies that carry this toolkit's routing key).
- `scripts/sync-global.sh --extras` does the same for `~/.claude/skills/`, and a run without it
  drops them from `INSTALL.json`.
- The Claude Code plugin route is `/plugin install brainstorm-toolkit-extras`.

An overlay for an extras skill lives beside it, at `extras/copilot/skills/<name>/` or
`extras/codex/skills/<name>/`, so it too installs only with `--extras`.

## Rules for a skill that lives here

1. **Core never depends on it.** A core skill may name an extras skill as a `/command` (with
   "if installed" or "(extras)"), but never cites a file inside one: that file is not there on
   a default install. `check_contracts.py`'s citation check and `check_install_refs.py` on a
   default install both catch it.
2. **Its routing is honest.** `metadata.brainstorm-toolkit-applies-to` reflects what the skill
   needs, the same rule the core set follows.
3. **Its description fits the budget.** Trigger words first, 550 characters or fewer.
4. **It is registered.** Every skill is listed under the `brainstorm-toolkit-extras` plugin's
   `skills` in `.claude-plugin/marketplace.json`, and has a row marked `(extras)` in the
   `README.md` skills table.
5. **The versions match.** `extras/.claude-plugin/plugin.json`'s `version` equals the root
   `plugin.json`'s (`extras-version-sync`), because the extras plugin has its own cache key.

## What ships here today

- `brainstorm-team` - 6-agent team for competitive and product research.
- `code-tour` - why-focused docstrings plus a guided reading path.
- `dead-code-review` - parallel dead-code, dead-doc and stale-plan scan.
- `docstring-sync` - repair docstrings and comments that drifted from their code.
- `plan-html` - render a markdown plan as a shareable HTML page.
- `test-check` - run configured tests, evals and log audits in a sub-agent.
