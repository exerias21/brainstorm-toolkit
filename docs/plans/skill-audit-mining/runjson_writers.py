"""Count which tool writes .claude/pipeline/*/run.json in transcripts.

Usage: runjson_writers.py <projects_dir>
"""
import json, os, sys, collections
root = sys.argv[1]
c = collections.Counter()
for dp, _, fs in os.walk(root):
    for f in fs:
        if not f.endswith('.jsonl'):
            continue
        for line in open(os.path.join(dp, f), encoding='utf-8', errors='replace'):
            if 'run.json' not in line or 'tool_use' not in line:
                continue
            try:
                r = json.loads(line)
            except Exception:
                continue
            for x in (r.get('message') or {}).get('content') or []:
                if not isinstance(x, dict) or x.get('type') != 'tool_use':
                    continue
                inp = x.get('input') or {}
                n = x.get('name')
                if n in ('Write', 'Edit') and str(inp.get('file_path', '')).endswith('run.json') and '/pipeline/' in str(inp.get('file_path', '')).replace('\\', '/'):
                    c[n] += 1
                elif n == 'Bash':
                    cmd = str(inp.get('command', ''))
                    if 'run.json' in cmd and '.claude/pipeline' in cmd and any(k in cmd for k in ('json.dump', '> ', 'jq ', 'mv ', 'tee ', 'write_text', 'os.replace')):
                        c['Bash-write'] += 1
print(dict(c))
