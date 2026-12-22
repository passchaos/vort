"""Recompute whole-frame throughput only from the 144 final visits."""
import collections
import itertools
import json
import math
from pathlib import Path
import statistics

ROLES = ("vort", "go", "libzstd")
METRICS = ("wall_ns", "thread_ns")

def paired(xs):
    return {"geomean":statistics.geometric_mean(xs),"ordered_epochs":xs,"min":min(xs),"max":max(xs)}

def calculate(plan, visits, fixtures):
    schedule=[(g['epoch'],g['case'],r,g['reps']) for g in plan['groups'] for r in g['roles']]
    assert len(visits)==len(schedule)==144 and len(fixtures)==len(plan['cases'])==8
    groups=collections.defaultdict(list)
    medians={}
    for row,(epoch,case,role,reps) in zip(visits,schedule):
        assert (row['epoch'],row['case'],row['role'])==(epoch,case,role)
        f=fixtures[case];v=row['samples']
        assert (row['raw'],row['wire'],row['size'])==(f['raw_sha'],f['wire_sha'],f['size'])
        assert len(v)==reps==(3 if case.endswith('full') else 5)
        assert all(all(isinstance(s[m],int) and s[m]>0 for m in METRICS) for s in v)
        expected=set(METRICS)|({'allocations','alloc_bytes'} if role=='go' else set())
        assert all(set(s)==expected for s in v)
        assert set(row['ticks'])=={'cpu4','cpu12'} and all(len(t)==8 and min(t)>=0 for t in row['ticks'].values())
        for m in METRICS:
            medians[case,role,epoch,m]=statistics.median(s[m] for s in v)
        groups[case,epoch].append(role)
    assert all({tuple(groups[c,k]) for k in range(6)}==set(itertools.permutations(ROLES)) for c in plan['cases'])
    result={}
    for m in METRICS:
        result[m]={}
        for case in plan['cases']:
            size=fixtures[case]['size']
            rows={r:[size*(1e9/2**20)/medians[case,r,e,m] for e in range(6)] for r in ROLES}
            stats={'mib_per_s':{r:statistics.geometric_mean(s) for r,s in rows.items()}}
            for a,b in [('vort','libzstd'),('vort','go'),('go','libzstd')]:
                stats[a+'_over_'+b]=paired([x/y for x,y in zip(rows[a],rows[b])])
            result[m][case]=stats
        aggs={}
        for a,b in [('vort','libzstd'),('vort','go'),('go','libzstd')]:
            key=a+'_over_'+b
            epochs=[statistics.geometric_mean(result[m][case][key]['ordered_epochs'][e] for case in plan['cases']) for e in range(6)]
            aggs[key]=paired(epochs)
        result[m]['equal_weight_eight_rows']=aggs
    for cpu in ('cpu4','cpu12'):
        busy=[];total=0;active=0;zero=0
        for row in visits:
            ticks=row['ticks'][cpu];t=sum(ticks);b=t-ticks[3]-ticks[4]
            total+=t;active+=b;zero+=int(t==0)
            if t:busy.append(b/t)
        result[cpu+'_ticks']={'total':total,'busy':active,'zero_tick_visits':zero,'visits_with_busy_ticks':sum(v>0 for v in busy),'visits_over_twenty_pct_busy':sum(v>.2 for v in busy)}
    result['measured_decodes']=sum(len(row['samples']) for row in visits)
    return result

def encode(o):
    return json.dumps(o,indent=2,sort_keys=True,allow_nan=False)+'\n'

if __name__=='__main__':
    root=Path(__file__).resolve().parent
    fixture=json.loads((root/'fixtures.json').read_bytes())['rows']
    if (root/'plan.json').is_file():
        plan_bytes=(root/'plan.json').read_bytes()
        visits_bytes=(root/'visits.jsonl').read_bytes()
    else:
        import tarfile
        with tarfile.open(root/'objects/visits.tar.xz') as archive:
            plan_bytes=archive.extractfile('plan.json').read()
            visits_bytes=archive.extractfile('visits.jsonl').read()
    plan=json.loads(plan_bytes)
    data=[json.loads(line) for line in visits_bytes.splitlines()]
    print(encode(calculate(plan,data,fixture)),end='')
