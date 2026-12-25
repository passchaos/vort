"""Offline verify two public push epochs, including original partial acquisition.
No native images, compiler, checkout or corpus is required or replayed.
"""
import gzip,hashlib,json,math,random,statistics
from pathlib import Path
P=Path(__file__).resolve().parent
read=lambda p:json.loads(p.read_text())
sha=lambda b:hashlib.sha256(b).hexdigest()
fx=read(P/'fixtures.json');reports=[]
for item in read(P/'index.json'):
 p=P/item['directory'];plan=read(p/'plan.json');build=read(p/'build.json');base=read(p/'baseline-build.json');s=read(p/'completed-summary.json');old=read(p/'original-summary.json')
 assert sha(gzip.decompress((p/'candidate.patch.gz').read_bytes()))==build['patch_sha256']
 assert sha(gzip.decompress((p/'source-manifest.json.gz').read_bytes()))==build['source_manifest_sha256']
 original=gzip.decompress((p/'original-visits.jsonl.gz').read_bytes());raw=[json.loads(x) for x in original.decode().splitlines()]
 assert sha(original)==old['raw_ledger_sha256'];original_ok=[v for v in raw if v['accepted']]
 assert len(original_ok)==old['qualified_triplets']
 if len(item['phases'])==2:
  assert not old['complete'] and not old['screen_gate_passed'] and len(raw)==172 and len(original_ok)==89
  reg=read(p/'supplement-registration.json');assert sha(original)==reg['original_ledger_sha256'];assert sha((p/'original-summary.json').read_bytes())==reg['original_summary_sha256']
  missing=set((r,v) for r in range(16) for v in range(6))-{(v['row'],v['visit']) for v in original_ok};assert missing=={tuple(x) for x in reg['missing_slots']}
  supplement=[json.loads(x) for x in gzip.decompress((p/'supplement-visits.jsonl.gz').read_bytes()).decode().splitlines()]
  assert all((v['row'],v['visit']) in missing for v in supplement)
  assert {(v['row'],v['visit']) for v in supplement if v['accepted']}==missing
  assert read(p/'supplement-isolation.json')['verified'];raw+=supplement
 assert read(p/'isolation.json')['verified']
 accepted=[v for v in raw if v['accepted']];assert len(accepted)==96 and len({(v['row'],v['visit']) for v in accepted})==96
 values={};row_refs={};frames=0
 for ix,row in enumerate(plan['rows']):
  visits=[v for v in accepted if v['row']==ix];assert len(visits)==6;assert sorted(v['visit'] for v in visits)==list(range(6));ratios=[];refs=[];med={r:[] for r in ['base','candidate','ref']};f=fx['rows'][row['case']]
  for v in visits:
   assert v['order']==plan['orders'][(ix+v['visit'])%6]
   assert all(max(b.values())<=plan['busy_ceiling'] for b in v['prechecks'].values());ns={}
   for role,c in v['children'].items():
    assert c['role']==role and c['case']==row['case'] and c['mode']==row['mode'] and c['life']==row['life']
    assert c['ic']==row['ic'] and c['oc']==row['oc'] and c['affinity']==[plan['cpu']]
    assert c['sha256']==(fx['library_sha'] if role=='ref' else base['sha256'] if role=='base' else build['sha256'])
    assert c['wire_sha']==f['wire_sha'] and c['plain_sha']==f['raw_sha'] and c['runner_sha']==fx['runner_sha']
    assert c['full_output_equal'] and c['guard_and_input_unchanged'];samples=c['samples'];frames+=len(samples)
    assert len(samples)==plan['frames_per_child']['full' if row['case'].endswith('-full') else 'other']
    assert all(x['result']==0 and x['read']==f['wire_bytes'] and x['written']==f['size'] for x in samples)
    times=[x['ns'] for x in samples];assert max(times)/min(times)<=plan['maximum_batch_ratio'];assert min(x['cpu_ns']/x['ns'] for x in samples)>=plan['minimum_cpu_wall_ratio']
    ns[role]=statistics.median(times);med[role].append(ns[role])
   ratios.append(ns['base']/ns['candidate']);refs.append(ns['ref']/ns['candidate'])
  values[ix]=ratios;row_refs[ix]=math.exp(statistics.mean(map(math.log,refs)));r=s['rows'][ix]
  assert abs(math.exp(statistics.mean(map(math.log,ratios)))-r['paired_ratio'])<1e-12
  assert abs(row_refs[ix]-r['candidate_ref_ratio'])<1e-12
  for role in med:
   assert abs(f['size']/1048576*1e9/statistics.median(med[role])-r['throughput_mib_s'][role])<1e-8
   memory={k:max(x[k] for v in visits for x in v['children'][role]['samples']) for k in ['live','peak','fixed']};assert memory==r['memory'][role]
 groups={}
 for name,ids in [('all',range(16)),('primary',plan['primary_indices']),('controls',plan['control_indices'])]:
  gm=math.exp(statistics.mean(statistics.mean(math.log(x) for x in values[ix]) for ix in ids));rng=random.Random(plan['bootstrap_seed']);boot=[]
  for _ in range(plan['bootstrap_resamples']):boot.append(math.exp(statistics.mean(statistics.mean(math.log(rng.choice(values[ix])) for _ in values[ix]) for ix in ids)))
  boot.sort();ci=[boot[249],boot[9749]];assert abs(gm-s['groups'][name]['geomean'])<1e-12;assert all(abs(a-b)<1e-12 for a,b in zip(ci,s['groups'][name]['bootstrap_95_ci']));groups[name]={'geomean':gm,'bootstrap_95_ci':ci,'candidate_reference_geomean':math.exp(statistics.mean(math.log(row_refs[ix]) for ix in ids))}
 bad=[r['row'] for r in s['rows'] if r['row'] in plan['control_indices'] and r['paired_ratio']<.98];assert bad==s['below_0_98_controls']
 assert s['complete'] and s['screen_gate_passed'] and frames==1728 and s['attempts']==len(raw) and s['retained_rejected_attempts']==len(raw)-96
 reports.append({'epoch':item['directory'],'groups':groups,'qualified_triplets':96,'measured_frames':frames,'all_retained_attempts':len(raw),'retained_rejections':len(raw)-96,'acquisition_phases':item['phases'],'below_0_98_controls':bad})
print(json.dumps({'offline_verified':True,'scope':'arithmetic and recorded identity/quality checks only; no native replay, stack validation or leadership proof','epochs':reports},indent=2))
