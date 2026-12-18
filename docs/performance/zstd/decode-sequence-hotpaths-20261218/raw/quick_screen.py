import subprocess, json, pathlib, statistics, math, sys, time
base=pathlib.Path(sys.argv[1]); cand=pathlib.Path(sys.argv[2])
fixtures=pathlib.Path('/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216/fixtures')
ref=pathlib.Path('/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0')
rows=sys.argv[3:]
outdir=pathlib.Path('/tmp/vort-quick-screen-20261218'); outdir.mkdir(exist_ok=True)
def run(bin, row, life, iterations, out):
    name, size, level = row.split('.')
    plain=fixtures/f'{name}.{size}.plain'; wire=fixtures/f'{name}.{size}.zstd.{level}.wire'
    cmd=['taskset','-c','13',str(bin),'--codec','zstd','--input',str(plain),'--encoded-input',str(wire),
         '--reference',str(ref),'--lifecycle',life,'--iterations',str(iterations),
         '--warmup','2','--rounds','6','--output',str(out)]
    subprocess.run(cmd,stdout=subprocess.DEVNULL,check=True)
    d=json.loads(out.read_text())
    ratios=[p['reference_ns']/p['vort_ns'] for p in d['pairs']]
    return statistics.median(ratios)
vals=[]
for row in rows:
    size=row.split('.')[1]
    iters=100 if size=='65536' else (12 if size=='1048576' else 1)
    for life in ('cold','prepared'):
        res={'B':[],'C':[]}
        for i,role in enumerate('BCCB'):
            bin=base if role=='B' else cand
            out=outdir/f'{row}.{life}.{i}.{role}.json'
            res[role].append(run(bin,row,life,iters,out))
        b=statistics.median(res['B']); c=statistics.median(res['C'])
        norm=c/b
        vals.append(norm)
        print(f'{row:22s} {life:8s} norm={norm:.4f} B={b:.4f} C={c:.4f}',flush=True)
print('geomean_norm', math.exp(sum(math.log(x) for x in vals)/len(vals)), 'n', len(vals))
