import subprocess, json, pathlib, statistics, math, sys, time, resource, os
base=pathlib.Path(sys.argv[1]); cand=pathlib.Path(sys.argv[2]); cpu=int(sys.argv[3]); outdir=pathlib.Path(sys.argv[4])
fixtures=pathlib.Path('/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216/fixtures')
ref=pathlib.Path('/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0')
outdir.mkdir(parents=True, exist_ok=False)
topology=pathlib.Path(f'/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list')
siblings=set(map(int, topology.read_text().strip().split(',')))
sibling=min(siblings - {cpu})
def ticks(c):
    for line in pathlib.Path('/proc/stat').read_text().splitlines():
        f=line.split()
        if f[0]==f'cpu{c}': return [int(x) for x in f[1:9]]
    raise ValueError(c)
def busy_fraction(before, after):
    total=sum(a-b for a,b in zip(after,before))
    idle=(after[3]-before[3])+(after[4]-before[4])
    return 1.0 - (idle/total if total>0 else 0.0)
def run_child(bin_path, row, life, iterations, out):
    name,size,level=row.split('.')
    plain=fixtures/f'{name}.{size}.plain'; wire=fixtures/f'{name}.{size}.zstd.{level}.wire'
    cmd=['taskset','-c',str(cpu),str(bin_path),'--codec','zstd','--input',str(plain),'--encoded-input',str(wire),
         '--reference',str(ref),'--lifecycle',life,'--iterations',str(iterations),
         '--warmup','2','--rounds','6','--output',str(out)]
    for attempt in range(80):
        sb=ticks(sibling); ub=resource.getrusage(resource.RUSAGE_CHILDREN)
        start=time.time_ns(); run=subprocess.run(cmd,stdout=subprocess.DEVNULL,check=True); end=time.time_ns()
        ua=resource.getrusage(resource.RUSAGE_CHILDREN); sa=ticks(sibling)
        report=json.loads(out.read_text())
        vp=[p['vort_ns'] for p in report['pairs']]; rp=[p['reference_ns'] for p in report['pairs']]
        cpu_ns=((ua.ru_utime-ub.ru_utime)+(ua.ru_stime-ub.ru_stime))*1e9
        wall_ns=end-start
        cpu_ratio=cpu_ns/wall_ns if wall_ns>0 else 0.0
        pair_ratio=max(max(vp)/min(vp), max(rp)/min(rp))
        sibling_busy=busy_fraction(sb,sa)
        if cpu_ratio>=0.95 and pair_ratio<=1.45 and sibling_busy<=0.08:
            ratios=[p['reference_ns']/p['vort_ns'] for p in report['pairs']]
            return statistics.median(ratios), run.returncode, attempt, cpu_ratio, pair_ratio, sibling_busy
        out.unlink(missing_ok=True)
        time.sleep(0.01)
    raise RuntimeError(f'could not qualify {out.name}')
corpora=('dickens','mozilla','mr','nci','ooffice','osdb','reymont','samba','sao','webster','x-ray','xml')
rows=[f'{c}.{size}.{level}' for c in corpora for size in ('65536','1048576','full') for level in (3,19)]
results=[]; norms=[]
for row in rows:
    size=row.split('.')[1]
    iters=100 if size=='65536' else (12 if size=='1048576' else 1)
    for life in ('cold','prepared'):
        key=f'{row}.{life}'
        role_vals={'B':[], 'C':[]}; meta=[]
        for i,role in enumerate('BCCB'):
            bin_path=base if role=='B' else cand
            out=outdir/f'{key}.{i}.{role}.json'
            med,rc,attempt,cr,pr,sb=run_child(bin_path,row,life,iters,out)
            role_vals[role].append(med); meta.append((role,attempt,round(cr,3),round(pr,3),round(sb,3)))
        b=statistics.median(role_vals['B']); c=statistics.median(role_vals['C']); norm=c/b
        norms.append(norm)
        results.append({'key':key,'norm':norm,'b_over_ref':b,'c_over_ref':c,'children':meta})
        print(f'{key:34s} norm={norm:.4f} B={b:.4f} C={c:.4f} {meta}',flush=True)
gm=lambda xs: math.exp(sum(math.log(x) for x in xs)/len(xs))
summary={'schema':'vort.zstd-decode-fullscreen.v1','cpu':cpu,'sibling':sibling,'rows':len(results),
         'geomean_norm':gm(norms),'min_norm':min(norms),'max_norm':max(norms),
         'rows_below_0_98':sum(1 for x in norms if x<0.98),
         'geomean_b_over_ref':gm([r['b_over_ref'] for r in results]),
         'geomean_c_over_ref':gm([r['c_over_ref'] for r in results]),
         'row_results':results}
(outdir/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
print('SUMMARY', json.dumps({k:v for k,v in summary.items() if k!='row_results'}))
