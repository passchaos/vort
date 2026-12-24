"""Offline independent checks of all compressed raw rows, ratios and bootstrap CI.

This verifies recorded observations and arithmetic, not absent binary/source
archives, physical isolation, or current-source performance.
"""
import gzip,hashlib,json,math,random,statistics
from pathlib import Path
P=Path(__file__).resolve().parent
read=lambda n:json.loads((P/n).read_text())
sha=lambda b:hashlib.sha256(b).hexdigest()
i=read('identity.json');plan=read('plan.json');s=read('summary.json');fx=read('fixtures.json')
assert sha(gzip.decompress((P/'candidate.patch.gz').read_bytes()))==i['patch_sha256']
raw=[json.loads(l) for l in gzip.decompress((P/'visits.jsonl.gz').read_bytes()).decode().splitlines()]
assert len(raw)==59
accepted=[v for v in raw if v['accepted']];assert len(accepted)==48
assert sum(not v['accepted'] for v in raw)==11
row_ratios=[];recorded_rows=[];frames=0
for row in range(8):
 visits=[v for v in accepted if v['row']==row];assert len(visits)==6
 assert sorted(v['visit'] for v in visits)==list(range(6))
 ratios=[];refs=[];medians={r:[] for r in ['base','candidate','ref']};memory={r:{} for r in medians}
 case,mode,life,ic,oc=plan['rows'][row];fixture=fx['rows'][case]
 for v in visits:
  assert list(v['order'])==plan['orders'][v['visit']]
  assert max(v['precheck_busy'].values())<=plan['busy_ceiling']
  ns={}
  for role,c in v['children'].items():
   assert c['role']==role and c['case']==case and c['mode']==mode and c['life']==life
   assert c['ic']==ic and c['oc']==oc and c['affinity']==[plan['cpu']]
   assert c['wire_sha']==fixture['wire_sha'] and c['plain_sha']==fixture['raw_sha']
   assert c['runner_sha']==fx['runner_sha']
   assert c['sha256']==(fx['library_sha'] if role=='ref' else i[role]['sha256'])
   assert c['full_output_equal'] and c['guard_and_input_unchanged']
   samples=c['samples'];assert len(samples)==plan['frames_per_child'];frames+=len(samples)
   assert all(x['result']==0 and x['read']==fixture['wire_bytes'] and x['written']==fixture['size'] for x in samples)
   times=[x['ns'] for x in samples];assert min(times)>0
   assert max(times)/min(times)<=plan['maximum_batch_ratio']
   assert min(x['cpu_ns']/x['ns'] for x in samples)>=plan['minimum_cpu_wall_ratio']
   ns[role]=statistics.median(times);medians[role].append(ns[role])
  ratios.append(ns['base']/ns['candidate']);refs.append(ns['ref']/ns['candidate'])
 ratio=math.exp(statistics.mean(map(math.log,ratios)));row_ratios.append(ratios)
 r=s['rows'][row];assert r['row']==row and r['visits']==6 and r['frames_per_role']==42
 assert abs(ratio-r['paired_ratio'])<1e-12
 assert all(abs(a-b)<1e-12 for a,b in zip(ratios,r['paired_ratios']))
 assert abs(math.exp(statistics.mean(map(math.log,refs)))-r['candidate_ref_ratio'])<1e-12
 for role in medians:
  throughput=fixture['size']/1048576*1e9/statistics.median(medians[role])
  assert abs(throughput-r['throughput_mib_s'][role])<1e-8
  memory[role]={k:max(x[k] for v in visits for x in v['children'][role]['samples']) for k in ['live','peak','fixed']}
 assert memory==r['memory'] and memory['base']==memory['candidate']
 recorded_rows.append(ratio)
gm=math.exp(statistics.mean(map(math.log,recorded_rows)));assert abs(gm-s['geomean'])<1e-12
assert abs(math.exp(statistics.mean(map(math.log,recorded_rows[:2])))-s['target_geomean'])<1e-12
assert [r for r,t in enumerate(recorded_rows) if t<.98]==s['below_0_98']
# Identical specified bootstrap method; independent implementation of arithmetic.
rng=random.Random(20261224);boots=[]
for _ in range(10000):
 logs=[]
 for values in row_ratios:
  logs.append(statistics.mean(math.log(rng.choice(values)) for _ in values))
 boots.append(math.exp(statistics.mean(logs)))
boots.sort();ci=[boots[249],boots[9749]]
assert all(abs(a-b)<1e-12 for a,b in zip(ci,s['bootstrap_95_ci']))
assert frames==1008 and s['complete'] and s['attempts']==len(raw)
print(json.dumps({'offline_verified':True,'scope':'preliminary development screen; full-epoch compilation isolation unproved; not binary replay','geomean':gm,'bootstrap_95_ci':ci,'target_geomean':s['target_geomean'],'qualified_triplets':len(accepted),'measured_frames':frames,'retained_rejected_attempts':len(raw)-len(accepted),'below_0_98':s['below_0_98']},indent=2))
