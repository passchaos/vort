"""Rerun the complete timing schedule with the restored original binaries on Linux."""
import argparse
import json
import os
from pathlib import Path
import subprocess
from verify import load, digest, calculate, encode, ROOT

def snapshots(cpu,sibling):
    selected={f'cpu{cpu}', f'cpu{sibling}'}
    return {r[0]:list(map(int,r[1:9])) for r in (s.split() for s in Path('/proc/stat').read_text().splitlines()) if r and r[0] in selected}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('restored',type=Path,help='Directory created with verify.py --restore')
    parser.add_argument('--cpu',type=int,default=4)
    parser.add_argument('--sibling',type=int,default=12)
    opt=parser.parse_args()
    root=opt.restored.resolve();image=root/'bin';inputs=root/'inputs'
    plan=load(root/'plan.json');identity=load(ROOT/'identity.json');cases=load(ROOT/'fixtures.json')['rows']
    assert digest((root/'plan.json').read_bytes())==identity['archive_members']['plan.json']
    for n,v in identity['images'].items():assert digest((image/n).read_bytes())==v['sha256']
    for case,v in cases.items():
        assert digest((inputs/(case+'.zst')).read_bytes())==v['wire_sha'] and digest((inputs/(case+'.raw')).read_bytes())==v['raw_sha']
    env=dict(os.environ,LD_LIBRARY_PATH=str(image))
    ld=subprocess.check_output(['ldd',image/'whole'],text=True,env=env)
    target=Path(next(s.split('=>')[1].split()[0] for s in ld.splitlines() if 'libzstd.so.1 =>' in s)).resolve()
    assert target==(image/'libzstd.so.1.6.0').resolve()
    with (root/'rerun-visits.jsonl').open('x',buffering=1) as stream:
        rows=[]
        for group in plan['groups']:
            case=group['case'];r=cases[case]
            for role in group['roles']:
                args=[image/'go-probe'] if role=='go' else [image/'whole',image/'vort.so' if role=='vort' else 'libzstd']
                cmd=['taskset','-c',str(opt.cpu),*args,inputs/(case+'.zst'),inputs/(case+'.raw'),str(group['reps'])]
                first=snapshots(opt.cpu,opt.sibling)
                samples=json.loads(subprocess.check_output(cmd,env=env))
                last=snapshots(opt.cpu,opt.sibling)
                ticks={logical:[b-a for a,b in zip(first[logical],last[logical])] for logical in first}
                row=dict(epoch=group['epoch'],case=case,role=role,ticks=ticks,samples=samples,wire=r['wire_sha'],raw=r['raw_sha'],size=r['size'])
                rows.append(row);print(json.dumps(row,separators=(',',':')),file=stream)
    print('Replayed',len(rows),'visits and',sum(len(r['samples']) for r in rows),'measured decodes, plus one guarded warmup per visit.')
    if (opt.cpu,opt.sibling)==(4,12):
        (root/'rerun-statistics.json').write_text(encode(calculate(plan,rows,cases)))
if __name__=='__main__':
    main()
