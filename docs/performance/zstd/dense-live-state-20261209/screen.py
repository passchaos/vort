import argparse, hashlib, json, math, random, statistics, subprocess, sys, time
from pathlib import Path
p=argparse.ArgumentParser(); p.add_argument('--repo', type=Path, default=Path.cwd()); p.add_argument('--work-dir', type=Path, required=True); p.add_argument('--tag',required=True); p.add_argument('--pairs',type=int,default=4); p.add_argument('--lifecycles',default='cold'); args=p.parse_args()
sys.path.insert(0, str(args.repo.resolve()/'tools/decode'))
from matrix import arguments
root=args.work_dir.resolve()
fs=json.loads((root/'screen-fixtures.json').read_text()); refs=json.loads((root/'references.json').read_text())
probes={'base':root/'base-probe','candidate':root/f'{args.tag}-probe'}
raw_dir=root/(args.tag+'-screen'); raw_dir.mkdir(exist_ok=True)
meta={'tag':args.tag,'pairs':args.pairs,'lifecycles':args.lifecycles.split(','),'source_base':'946739f','cpu':15,'rounds':6,'warmup':2,'probes':{k:{'path':str(v),'sha256':hashlib.sha256(v.read_bytes()).hexdigest()} for k,v in probes.items()},'fixtures':fs,'references':refs,'method':'alternating AB/BA fresh processes per fixture; six inner Vort/reference rounds, two warmups; exact batch output checks in probe'}
manifest_path=raw_dir/'manifest.json'
if manifest_path.exists() and json.loads(manifest_path.read_text()) != meta:
 raise ValueError('Existing screen configuration or binaries changed; use a fresh work directory')
manifest_path.write_text(json.dumps(meta,indent=2))
rows=[]; started=time.time()
for lifecycle in meta['lifecycles']:
 for f in fs:
  key=f"{f['name']}-{f['size']}-l{f['level']}-{lifecycle}"
  row={'key':key,'fixture_key':f['key'],'lifecycle':lifecycle,'speedups':[],'reference_drift':[],'normalized_speedups':[]}
  for pair in range(args.pairs):
   reports={}
   for label in (['base','candidate'] if pair%2==0 else ['candidate','base']):
    dest=raw_dir/f'{key}-p{pair}-{label}.json'
    task={'fixture':f,'iterations':100 if f['size']=='65536' else 20,'lifecycle':lifecycle}
    cmd=['taskset','-c','15',*arguments(probes[label],task,refs,{'rounds':6,'warmup':2})]
    if not dest.exists():
     r=subprocess.run(cmd,text=True,capture_output=True,check=True,timeout=120)
     report=json.loads(r.stdout)
     dest.write_text(json.dumps({'argv':cmd,'report':report},indent=2))
    saved=json.loads(dest.read_text())
    assert saved['argv']==cmd
    report=saved['report']
    assert report['provenance']['executable_sha256']==meta['probes'][label]['sha256']
    assert report['input_sha256']==f['input_sha256'] and report['encoded_sha256']==f['encoded_sha256']
    assert all(report['validation'][k] for k in ('every_iteration_count','full_output_per_batch','guards_per_batch','input_unchanged_per_batch'))
    reports[label]=report['summary']
   b,c=reports['base'],reports['candidate']
   speed=b['vort_median_ns']/c['vort_median_ns']; drift=b['reference_median_ns']/c['reference_median_ns']
   row['speedups'].append(speed); row['reference_drift'].append(drift); row['normalized_speedups'].append(speed/drift)
  row['speedup_geomean']=math.exp(statistics.mean(map(math.log,row['speedups'])))
  row['reference_drift_geomean']=math.exp(statistics.mean(map(math.log,row['reference_drift'])))
  rows.append(row)
  print(key, f"speedup={row['speedup_geomean']:.5f}", f"reference={row['reference_drift_geomean']:.5f}",flush=True)
(raw_dir/'rows.json').write_text(json.dumps(rows,indent=2))
rng=random.Random(0x1209)
summary={'method':'fixed-row paired-log bootstrap resampling outer AB/BA pairs within each row; 5000 resamples, seed 0x1209','rows':len(rows),'elapsed_s':time.time()-started,'groups':{}}
for lifecycle in meta['lifecycles']:
 group=[r for r in rows if r['lifecycle']==lifecycle]
 logs=[[math.log(v) for v in r['speedups']] for r in group]
 samples=sorted(math.exp(statistics.mean(statistics.mean(rng.choices(v,k=len(v))) for v in logs)) for _ in range(5000))
 summary['groups'][lifecycle]={'speedup_geomean':math.exp(statistics.mean(statistics.mean(v) for v in logs)),'ci95':[samples[125],samples[4875]],'min_row':min(r['speedup_geomean'] for r in group),'reference_drift':math.exp(statistics.mean(math.log(r['reference_drift_geomean']) for r in group))}
(raw_dir/'summary.json').write_text(json.dumps(summary,indent=2)); print(json.dumps(summary,indent=2),flush=True)
