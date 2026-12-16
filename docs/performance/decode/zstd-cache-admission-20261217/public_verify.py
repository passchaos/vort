"""Check fresh144, exact Short6, and readonly Main/Ring288 without execution."""
import ast,hashlib,json,os,sys
from pathlib import Path,PurePosixPath
from archive_io import require
from producer_verify import IMAGES
PLAN='175b2f60d1e172cd662ca3fbcd419b0c00719e889936dcf2ffd9f0c57fde374f'
PUBLIC='5d1e9da03c4be854b6ab9611aa8449ee958a78ae77ed9bae8b679b951b7ae40f'
SHORT='567f74f76b615187f554c60c2d92cf1d6303ee8dcadfbba4e2761b222ce25516'
SCOPE='7cb8cd151d639e6330046e023f3b313da3a377178cc0d82d2cd1e28603d99f68'
class MetadataPath(PurePosixPath):
 def resolve(self):return MetadataPath(os.path.normpath(str(self)))

def verify(c):
 prefix='public/';plan=c.doc(prefix+'plan.json');frozen=c.doc(prefix+'native-frozen.json');public=c.doc(prefix+'public.json');short=c.doc(prefix+'short-public.json');scope=c.doc(prefix+'scope-final.json')
 require(c.sha(prefix+'plan.json')==PLAN and c.sha(prefix+'public.json')==PUBLIC and c.sha(prefix+'short-public.json')==SHORT and c.sha(prefix+'scope-final.json')==SCOPE==plan['scope_final_sha256'],'Public exact pins')
 require(plan['candidate_source_state']==c.manifest['source_states']['admission'] and plan['candidate']['source_digest']==c.manifest['source_states']['admission']['digest'],'Public source3333')
 for role in ('main','ring'):
  require(plan['controls_source_states'][role]['sha256']==c.manifest['source_states'][role]['sha256'],'Public controls source bytes')
 for role,image in plan['probes'].items():require(image['sha256']==IMAGES[role],'Public actual three images')
 for n,h in plan['dependencies'].items():require(c.sha(prefix+n)==h,'Public static dependency')
 require(c.sha(prefix+'native-frozen.json')==plan['manifest_sha256'] and len(frozen['fixtures'])==72 and len(frozen['tasks'])==144,'Public frozen fixtures')
 for stage in ('controls','freeze','public','short-public','replay'):
  t=c.doc(prefix+stage+'-terminal.json');require(t['returncode']==0 and t['waited_terminal'] and t['identity_after_verified'] and t['foreign_signals_sent']==0 and t['timing_executed'] is False and t['timing_eligible'] is False and c.data(prefix+stage+'.exit')==b'0\n','True public stage terminal')
  for stream in ('stdout','stderr'):require(t[stream+'_sha256']==c.sha(prefix+stage+'.'+stream),'Public stage stdout/stderr')
  for side in ('before','after'):
   require(t[side+'_sha256']==c.sha(prefix+stage+'-controls-'+side+'.json'),'Public stage snapshot hash')
   snap=c.doc(prefix+stage+'-controls-'+side+'.json')
   for role,state in snap['source_states'].items():require(state['sha256']==c.manifest['source_states'][role]['sha256'] and state['dependency']['sha256']==c.manifest['source_states'][role]['dependency']['sha256'],'Stage source/Vail')
   for original,d in snap['fixture_reference'].items():require(d['sha256']==c.manifest['immutable'][original]['sha256'] and d['bytes']==c.manifest['immutable'][original]['bytes'],'Stage108 fixture/reference')
   if 'candidate_source_state' in snap:require(snap['candidate_source_state']==c.manifest['source_states']['admission'],'Stage candidate source')
  if stage!='freeze':require(c.doc(prefix+stage+'-controls-before.json')==c.doc(prefix+stage+'-controls-after.json'),'Stage equality')
  if stage in ('public','short-public'):require(t['receipt_sha256']==c.sha(prefix+stage+'.json'),'Public receipt true terminal')
 require(public['complete'] and public['report_count']==144 and short['complete'] and short['report_count']==6 and public['plan_sha256']==short['plan_sha256']==PLAN and public['timing_eligible'] is False and short['timing_eligible'] is False,'144+Short6 scope')
 controls=c.doc(prefix+'controls-replay.json');require(controls['complete'] and controls['main_count']==controls['ring_count']==144 and controls['native_executed'] is False and len(controls['reports'])==288,'Readonly controls')
 priming=c.doc(prefix+'priming-evidence.json');require(priming['same_compare_source_all_three_roles'] and priming['additional_native_prime']==0,'Original prime remains one')
 for role,entry in priming['roles'].items():require(entry['prepared_native_prime']==1 and entry['cold_native_prime']==0 and entry['sha256']==c.sha('source/'+role+'/tools/decode/compare.zig'),'Same existing tool priming source')
 pre=c.doc(prefix+'pre-correction-index.json');require(pre['inert'] and pre['native_executed'] is False,'Precorrection metadata inert')
 replay=c.doc(prefix+'replay.json');require(replay['normal_count']==144 and replay['short_count']==6 and replay['controls_readonly_count']==288 and replay['native_executed'] is False and replay['normal_receipt_sha256']==PUBLIC and replay['short_receipt_sha256']==SHORT,'Replay144/6/288')
 material=c.root.parent/'public-replay';material.mkdir()
 for n in c.manifest['files']:
  if n.startswith(prefix):
   q=material/n[len(prefix):];q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(c.data(n))
 modules=('fixtures','pmu_evidence','evidence','matrix');previous={n:sys.modules.pop(n,None) for n in modules};sys.path.insert(0,str(material/'helpers'))
 try:
  import evidence,matrix
  evidence.Path=MetadataPath
  ns=dict(ROOT=material,read=lambda q:json.loads(Path(q).read_bytes()),task_id=matrix.task_id,SHORT_BASES=('zstd_nci_1048576_19_prepared','zstd_dickens_1048576_3_prepared'))
  wanted={'declared_tasks','row_configuration','condition_provenance','validate_condition_receipt'};tree=ast.parse(c.data(prefix+'conditions.py').decode());nodes=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in wanted];require(len(nodes)==4,'Original condition AST');exec(compile(ast.Module(body=nodes,type_ignores=[]),'conditions.py','exec'),ns)
  rows=ns['declared_tasks']();require(rows==scope['conditions'] and len(rows)==14,'Corrected exact14 declaration')
  short_rows={r['label']:r for r in rows if r['variant']=='short'}
  require(len(short_rows)==2 and all(r['native']['total_vort_decodes']==7 and r['native']['declared_native_prime']==1 and r['native']['rounds']==6 and r['native']['warmup']==0 for r in short_rows.values()),'Short1+6=7')
  tasks={matrix.task_id(t):t for t in frozen['tasks']}
  def check(logical,row,role):
   task,config=ns['row_configuration'](frozen,0,row,public=True);raw=c.doc(logical);image=plan['probes'][role]
   require(raw['argv']==['taskset','-c','0',*matrix.arguments(image['path'],task,frozen['references'],config)] and raw['returncode']==0 and hashlib.sha256(raw['stdout'].encode()).hexdigest()==raw['stdout_sha256'],'Actual raw public argv/SHA/exit')
   evidence.validate_report(json.loads(raw['stdout']),task,frozen|dict(config=config,probe_sha256=image['sha256']),verify_files=False)
   if 'condition' in raw:ns['validate_condition_receipt'](raw,row,task,config)
   if row['variant']=='short':require(raw['condition']['total_vort_decodes']==7 and raw['condition']['additional_native_prime']==0,'Raw Short one existing prime')
  require(set(public['reports'])=={'public/admission/'+n+'.json' for n in tasks},'Exactly144 fresh candidate records')
  for n,h in public['reports'].items():
   require(c.sha(prefix+n)==h,'Public raw144 SHA');label=Path(n).stem;t=tasks[label];row=dict(label=label,variant='normal',task=t,native=dict(iterations=t['iterations'],warmup=2,rounds=6,lifecycle=t['lifecycle']));check(prefix+n,row,'admission')
  expected={'short-public/'+role+'/'+label+'.json' for role in ('main','ring','admission') for label in short_rows};require(set(short['reports'])==expected,'Exactly6 fresh short records')
  for n,h in short['reports'].items():require(c.sha(prefix+n)==h,'Short6 SHA');check(prefix+n,short_rows[Path(n).stem],Path(n).parts[1])
  seen={'main':set(),'ring':set()}
  for original,d in controls['reports'].items():
   descriptor=c.manifest['controls'][original];require(descriptor['sha256']==d['sha256']==c.sha(descriptor['logical']) and d['readonly'],'Controls raw SHA');label=Path(original).stem;role=d['role'];require(label not in seen[role] and label in tasks,'Controls unique144');seen[role].add(label);t=tasks[label];check(descriptor['logical'],dict(label=label,variant='normal',task=t,native=dict(iterations=t['iterations'],rounds=6,warmup=2,lifecycle=t['lifecycle'])),role)
  require(seen['main']==seen['ring']==set(tasks),'ExactMain/Ring144each')
 finally:
  sys.path.pop(0)
  for n in modules:
   sys.modules.pop(n,None)
   if previous[n] is not None:sys.modules[n]=previous[n]
 return dict(public_fresh_candidate=144,public_short_records=6,readonly_controls=288,short_prepared_existing_prime=1,short_recorded_decodes=6,short_total_vort_decodes=7,public_actual_returncodes=[0]*5,public_durations_eligible=False,precorrection_inert=True)
