"""Mine Claude Code transcripts for toolkit usage.

Usage: python mine.py <projects_dir> <out.json>
Counts, per toolkit file, how often it was invoked (Skill tool / slash command)
or opened (Read tool / cat|sed|head of the path) across all sessions.
"""
import json, os, re, sys, collections

root, out = sys.argv[1], sys.argv[2]
SK = re.compile(r'(skills/[a-z0-9-]+/(?:SKILL\.md|templates/[\w.-]+|references/[\w.-]+))')
skill_inv = collections.Counter()
file_reads = collections.Counter()
sessions_with = collections.defaultdict(set)
cmd_inv = collections.Counter()
proj_sessions = collections.Counter()
nsess = 0
for proj in os.listdir(root):
    pd = os.path.join(root, proj)
    if not os.path.isdir(pd):
        continue
    for dp, _, fs in os.walk(pd):
        for f in fs:
            if not f.endswith('.jsonl'):
                continue
            nsess += 1
            proj_sessions[proj] += 1
            sid = os.path.join(dp, f)
            try:
                fh = open(sid, encoding='utf-8', errors='replace')
            except OSError:
                continue
            for line in fh:
                if '"tool_use"' not in line and 'command-name' not in line:
                    continue
                try:
                    r = json.loads(line)
                except Exception:
                    continue
                msg = r.get('message') or {}
                content = msg.get('content')
                if isinstance(content, str):
                    for m in re.findall(r'<command-name>/?([\w:-]+)</command-name>', content):
                        cmd_inv[m] += 1
                    continue
                if not isinstance(content, list):
                    continue
                for c in content:
                    if not isinstance(c, dict):
                        continue
                    if c.get('type') == 'text':
                        for m in re.findall(r'<command-name>/?([\w:-]+)</command-name>', c.get('text', '')):
                            cmd_inv[m] += 1
                    if c.get('type') != 'tool_use':
                        continue
                    name = c.get('name')
                    inp = c.get('input') or {}
                    if name == 'Skill':
                        s = str(inp.get('skill', '')).split(':')[-1]
                        skill_inv[s] += 1
                        sessions_with['skill:' + s].add(sid)
                        continue
                    text = ''
                    if name == 'Read':
                        text = str(inp.get('file_path', ''))
                    elif name in ('Bash', 'PowerShell'):
                        cmd = str(inp.get('command', ''))
                        if re.search(r'\b(cat|sed|head|tail|less|Get-Content)\b', cmd):
                            text = cmd
                    if not text:
                        continue
                    for m in set(SK.findall(text.replace('\\', '/'))):
                        file_reads[m] += 1
                        sessions_with[m].add(sid)
json.dump({
    'sessions': nsess,
    'projects': proj_sessions.most_common(),
    'skill_invocations': skill_inv.most_common(),
    'slash_commands': cmd_inv.most_common(60),
    'file_reads': sorted(((k, v, len(sessions_with[k])) for k, v in file_reads.items()), key=lambda x: -x[2]),
    'skill_sessions': {k: len(v) for k, v in sessions_with.items() if k.startswith('skill:')},
}, open(out, 'w'), indent=1)
print('sessions', nsess)
