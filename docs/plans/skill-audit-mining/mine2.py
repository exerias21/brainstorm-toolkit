"""Per-session view: for sessions that invoked a toolkit skill, which of its
templates/references did the main thread open? Also counts subagent (sidechain)
reads separately. Usage: python mine2.py <projects_dir>"""
import json, os, re, sys, collections

root = sys.argv[1]
SK = re.compile(r'skills/([a-z0-9-]+)/(templates|references)/([\w.-]+)')
TOOLKIT = {'sdlc', 'brainstorm', 'task', 'orchestrate-parallel-agents', 'session-handoff', 'sdlc-status', 'repo-onboarding', 'repo-health'}
per = collections.defaultdict(lambda: collections.Counter())
nsk = collections.Counter()
for dp, _, fs in os.walk(root):
    for f in fs:
        if not f.endswith('.jsonl'):
            continue
        invoked = set(); opened = set()
        for line in open(os.path.join(dp, f), encoding='utf-8', errors='replace'):
            if 'tool_use' not in line and 'command-name' not in line:
                continue
            for m in re.findall(r'<command-name>/?(?:brainstorm-toolkit:)?([\w-]+)</command-name>', line):
                if m in TOOLKIT:
                    invoked.add(m)
            try:
                r = json.loads(line)
            except Exception:
                continue
            c = (r.get('message') or {}).get('content')
            if not isinstance(c, list):
                continue
            for x in c:
                if not isinstance(x, dict) or x.get('type') != 'tool_use':
                    continue
                inp = x.get('input') or {}
                if x.get('name') == 'Skill':
                    s = str(inp.get('skill', '')).split(':')[-1]
                    if s in TOOLKIT:
                        invoked.add(s)
                t = json.dumps(inp).replace('\\\\', '/')
                for m in SK.findall(t):
                    opened.add(m)
        for s in invoked:
            nsk[s] += 1
            for (sk, kind, fn) in opened:
                if sk == s or (s == 'brainstorm' and sk == 'sdlc') or (s == 'task' and sk == 'sdlc'):
                    per[s][f'{sk}/{kind}/{fn}'] += 1
for s, n in nsk.most_common():
    print(f'== {s}: {n} sessions invoked it')
    for k, v in per[s].most_common():
        print(f'   {v:3} ({100*v//n:3}%) {k}')
