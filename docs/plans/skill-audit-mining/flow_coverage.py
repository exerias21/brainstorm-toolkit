"""Count validate.json files whose data.flow is non-empty.

Usage: flow_coverage.py <pipeline_dir>  (a project's .claude/pipeline directory)
"""
import json,glob,collections,os,sys
os.chdir(sys.argv[1])
c=collections.Counter(); samples=[]
files=glob.glob('*/stage-outputs/validate.json'); c['runs with validate.json']=len(files); c['runs total']=len(glob.glob('*/run.json'))
for f in files:
    try: d=json.load(open(f, encoding='utf-8', errors='replace'))
    except Exception: c['unreadable']+=1; continue
    data=d.get('data') or {}
    fl=data.get('flow')
    if fl is None: c['no flow key']+=1; continue
    if not fl: c['flow empty']+=1; continue
    c['flow present']+=1
    c['witnessed=%s'%data.get('flow_witnessed')]+=1
    for x in fl:
        if isinstance(x,dict):
            v=str(x.get('verdict') or x.get('status') or x.get('result') or '?')
        else:
            s=str(x); v=next((k for k in ('MISMATCH','MISSING','UNCLEAR','OK','MATCH') if k in s),'other')
            if v in('MISMATCH','MISSING') and len(samples)<4: samples.append((f.split('/')[0],s[:220]))
        c['step:'+v]+=1
print(json.dumps(c,indent=0))
for s in samples: print(s)
k=collections.Counter()
for f in files:
    slug=f.split('/')[0]
    try: d=json.load(open(f, encoding='utf-8', errors='replace')); r=json.load(open(slug+'/run.json', encoding='utf-8', errors='replace'))
    except Exception: continue
    has=bool((d.get('data') or {}).get('flow'))
    plan=r.get('plan_file') or r.get('plan') or (r.get('input') or {}).get('plan_file') if isinstance(r.get('input'),dict) else r.get('plan_file') or r.get('plan')
    k[('flow' if has else 'noflow', 'plan' if plan else 'noplan')]+=1
print(k)
