import csv
import hashlib
import itertools
import json
import os
from pathlib import Path
import random
import statistics
import subprocess
import time

r=Path(__file__).resolve().parent
w=Path((r/'scratch').read_text().strip())
clock=r.parent/'zstd-push-ring-tables-clock-20261222'
wire_root=Path((clock/'scratch').read_text().strip())/'inputs'
fixtures=json.loads((clock/'fixtures.json').read_bytes())['rows']
cases=['dickens-1m','dickens-full','ooffice-1m','ooffice-full','mr-slice','mozilla-slice','reymont-slice','samba-slice']
roles=['vort','go','libzstd']
base_order=list(itertools.permutations(roles))
groups=[]
for epoch in range(6):
    order=cases.copy()
    random.Random(20261223+epoch).shuffle(order)
    for case in order:
        groups.append(dict(epoch=epoch,case=case,roles=base_order[(cases.index(case)+epoch)%6],reps=3 if case.endswith('full') else 5))
plan=dict(scope='Matched whole-frame public retained decode into a caller-owned full destination. Diagnostic acquisition on CPU4, sharing host resources; separate from incremental push and release gates.',cases=cases,roles=roles,groups=groups,pre_registered_ns=time.time_ns(),cpu=4,smt=12,cpu_policy='same logical CPU for all children; retain all visits and observed ticks, no throughput acceptance decision',go='one decoder and output, GOMAXPROCS=1, WithDecoderConcurrency(1), WithDecodeAllCapLimit(true), use default low-memory and GC settings',git_tree='241bd493b54fc6569820b19b596417d0230bb8d0')
assert not (r/'visits.jsonl').exists()
(r/'plan.json').write_text(json.dumps(plan,indent=2)+'\n')
sha=lambda p:hashlib.sha256(Path(p).read_bytes()).hexdigest()
checks={'go':('go-build.json','elf','go-probe'),'vort':('zig-build.json','elf','vort.so'),'libzstd':('c-build.json','driver','whole')}
for _,(f,key,im) in checks.items():
    assert sha(w/im)==json.loads((r/f).read_bytes())[key]
def ticks():
    return {row.split()[0]:list(map(int,row.split()[1:9])) for row in Path('/proc/stat').read_text().splitlines() if row.split() and row.split()[0] in ['cpu4','cpu12']}
with (r/'visits.jsonl').open('x',buffering=1) as f:
    for g in groups:
        fx=fixtures[g['case']]
        raw=wire_root/(g['case']+'.raw')
        wire=wire_root/'wire'/(g['case']+'.zst')
        assert fx['raw_sha']==sha(raw) and fx['wire_sha']==sha(wire)
        for role in g['roles']:
            args=([str(w/'go-probe')] if role=='go' else [str(w/'whole'),str(w/'vort.so') if role=='vort' else 'libzstd'])+[str(wire),str(raw),str(g['reps'])]
            before=ticks()
            run=subprocess.run(['taskset','-c','4',*args],capture_output=True)
            if run.returncode:raise RuntimeError((g,role,run.returncode,run.stderr.decode(errors='replace')))
            samples=json.loads(run.stdout)
            after=ticks()
            assert len(samples)==g['reps'] and all(s['wall_ns']>0 and s['thread_ns']>0 for s in samples)
            rec=dict(epoch=g['epoch'],case=g['case'],role=role,ticks={cpu:[y-x for x,y in zip(xs,after[cpu])] for cpu,xs in before.items()},samples=samples,wire=fx['wire_sha'],raw=fx['raw_sha'],size=fx['size'])
            print(json.dumps(rec,separators=(',',':')),file=f)
        if g['case']==cases[-1]:print(g['epoch'],g['case'],'ok',flush=True)
