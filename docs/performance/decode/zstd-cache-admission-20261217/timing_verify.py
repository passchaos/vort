"""Replay retained Admission14 windows and original incomplete result offline."""
import ast,hashlib,json,math,statistics,sys,tarfile,io
from types import ModuleType
from pathlib import Path
from archive_io import require
from producer_verify import IMAGES
from public_verify import MetadataPath,PUBLIC,SHORT,SCOPE
PLAN='58870c3ffd7c514a562318f8973d15d1026d6f87a737a9b67b2921c2bae1e24d'
RESULT='225b473e4d2cd44955253c457e424945bfd59557fed09efa9f9b4e26c7405bd8'
SUMMARY='1deace6be28464b9aa0f260253b6a2dbc372a485deb9ecf43559e18e802594d2'
ARCHIVE='90f9295bc9cc825e931bc3ce06203783819d9032d0ba47039eeeca67c8430e6c'

def verify(c):
 prefix='managed/';index=c.doc('managed-origin/archive-manifest.json');observed={};aliases={}
 require(c.sha('managed-origin/managed-raw.tar.gz')==ARCHIVE,'Exact managed raw archive')
 with tarfile.open(fileobj=io.BytesIO(c.data('managed-origin/managed-raw.tar.gz')),mode='r:gz') as bundle:
  for m in bundle:
   require((m.isfile() or m.islnk()) and not m.issparse() and not m.name.startswith('/') and all(x not in ('','..','.') for x in m.name.split('/')) and m.name not in observed,'Safe managed member')
   if m.islnk():require(m.linkname in observed,'Confined backward hardlink');aliases[m.name]=m.linkname
   raw=bundle.extractfile(m).read();observed[m.name]=dict(bytes=len(raw),sha256=hashlib.sha256(raw).hexdigest())
 require(observed==c.manifest['managed_files'] and aliases==c.manifest['managed_aliases'] and len(observed)==8495 and set(observed)==set(index['files'])|{'archive-manifest.json'},'All8495 managed members')
 for n,d in observed.items():
  require(c.sha(prefix+n)==d['sha256'],'Managed logical SHA')
  if n!='archive-manifest.json':require(d==index['files'][n],'Managed original index')
 require(all(observed[a]==observed[b] for a,b in aliases.items()),'Sealed aliases exact')
 plan=c.doc(prefix+'plan.json');frozen=c.doc(prefix+'native-frozen.json');result=c.doc(prefix+'result.json');summary=c.doc(prefix+'post/summary.json');run='runs/'+c.manifest['managed_run']+'/'
 require(c.sha(prefix+'plan.json')==PLAN and c.sha(prefix+'result.json')==RESULT and c.sha(prefix+'post/summary.json')==SUMMARY,'Exact original plan/result/summary')
 require(plan['public_sha256']==PUBLIC and plan['short_public_sha256']==SHORT and plan['scope_final_sha256']==SCOPE and c.sha(prefix+'input/public.json')==PUBLIC and c.sha(prefix+'input/short-public.json')==SHORT,'Actual public/short/scope binding')
 for role,state in plan['source_states'].items():require(state['sha256']==c.manifest['source_states'][role]['sha256'] and state['dependency']['sha256']==c.manifest['source_states'][role]['dependency']['sha256'],'Timing source/Vail bytes')
 for role,image in plan['probes'].items():require(image['sha256']==IMAGES[role],'Timing three exact images')
 for n,h in plan['scripts'].items():require(c.sha(prefix+n)==h,'Timing script pins')
 source=c.doc(prefix+run+'source-before.json');require(source==c.doc(prefix+run+'source-after.json')==c.doc(prefix+'post/source-before.json')==c.doc(prefix+'post/source-after.json'),'Timing source snapshots equal')
 for original,d in source['fixture_reference'].items():require(d['sha256']==c.manifest['immutable'][original]['sha256'] and d['bytes']==c.manifest['immutable'][original]['bytes'],'Timing109 fixture/ref identities')
 pins=c.doc(prefix+run+'immutable-pins.json');require(len(pins)==599 and set(pins)==set(c.manifest['pins']),'All599 pins')
 for original,h in pins.items():require(h==c.manifest['pins'][original]['sha256']==c.sha(c.manifest['pins'][original]['logical']),'Immutable content pin')
 t=c.doc(prefix+run+'supervisor-terminal.json');controller=c.doc(prefix+run+'controller-result.json')
 require(t['returncode']==controller['returncode']==2 and t['waited_terminal'] and t['actual_os_argv']==t['argv'] and c.data(prefix+'timing.exit')==c.data(prefix+run+'controller.exit')==b'2\n','True timing actual2')
 require(controller['native_attempts']==controller['last_verified_native']==1260 and controller['source_before_after_equal'] and all(controller['immutable_unchanged'].values()) and len(controller['immutable_unchanged'])==599,'1260 all verified/source/pins')
 require(t['external_signals_sent']==controller['external_signals_sent']==0 and t['native_restarted'] is False and controller['native_restarted'] is False and t['owned_processes']==controller['owned_processes']==[],'No signals/restart/owned tree')
 require(t['result_sha256']==RESULT and t['plan_sha256']==PLAN and t['public_sha256']==PUBLIC,'External terminal result pin')
 for stream in ('stdout','stderr'):require(t[stream+'_sha256']==c.sha(prefix+run+'controller.'+stream)==c.sha(prefix+'timing.'+stream),'Actual timing raw stdio')
 require(summary['actual_returncode']==2 and summary['attempted_windows']==summary['readonly_replayed_windows']==140 and summary['native_attempts']==summary['last_verified_native']==summary['readonly_replayed_children']==1260 and summary['qualified_windows']==21 and summary['complete_aggregate_rows']==7 and len(summary['missing_aggregate_rows'])==7 and summary['partial_window_children']==[],'140/1260/21/seven missing')
 require(summary['performance_pass'] is None and result['performance_pass'] is False and result['complete'] is False and 'contrasts' not in result and all(summary[r]['target_gm'] is None and summary[r]['target_ci95'] is None and summary[r]['control_floor'] is None and summary[r]['gate_evaluable'] is False for r in ('primary','incremental')),'Incomplete not all-failed; no full GM/CI')
 require(summary['foreign_wait_events']==summary['native_overlap_events']==summary['external_signals_sent']==0 and summary['native_restarted'] is False and summary['production_adoption'] is False and summary['leadership_claim'] is False,'No overlap/resampling/adoption')
 replay=c.doc(prefix+'post/replay-terminal.json');require(replay['returncode']==0 and replay['waited_terminal'] and replay['native_execution'] is False and replay['native_restarted'] is False and replay['summary_sha256']==SUMMARY and c.data(prefix+'post/replay.exit')==b'0\n','Once readonly replay actual0')
 for stream in ('stdout','stderr'):require(replay[stream+'_sha256']==c.sha(prefix+'post/replay.'+stream),'Readonly replay stdio')
 events=[json.loads(x) for x in c.data(prefix+run+'events.jsonl').decode().splitlines()];require(not any(x['event'] in ('foreign-wait','native-overlap-abort') for x in events),'No wait/overlap events')
 guards=[n for n in observed if n.startswith(run+'snapshots/')]
 for n in guards:
  g=c.doc(prefix+n);require(g.get('signals_sent',0)==0 and g.get('owned_processes',[])==[] and not g.get('foreign',[]),'Every pure guard remains foreign-free')
 material=c.root.parent/'managed-replay';material.mkdir()
 for n in observed:
  q=material/n;q.parent.mkdir(parents=True,exist_ok=True);q.write_bytes(c.data(prefix+n))
 modules=('fixtures','pmu_evidence','evidence','matrix','row_config');previous={n:sys.modules.pop(n,None) for n in modules};sys.path.insert(0,str(material/'helpers'))
 try:
  import evidence,matrix
  evidence.Path=MetadataPath
  def refuse(*a,**k):raise RuntimeError('Offline verifier refuses native/non-replay/CI primitive')
  def sha_file(q):return hashlib.sha256(Path(q).read_bytes()).hexdigest()
  scope=plan['scope'];ns=dict(ROOT=material,Path=Path,hashlib=hashlib,json=json,math=math,statistics=statistics,ROLES=tuple(scope['roles']),CASES=tuple(scope['cases']),CPUS=tuple(scope['cpus']),SCOPE=scope,SHORT_BASES=('zstd_nci_1048576_19_prepared','zstd_dickens_1048576_3_prepared'),CONTRASTS={'admission/main':('admission','main'),'admission/ring':('admission','ring')},CONTRAST_TARGETS=plan['contrasts'],read=lambda q:json.loads(Path(q).read_bytes()),sha_file=sha_file,task_id=matrix.task_id,arguments=matrix.arguments,validate_report=evidence.validate_report,least_delayed_child=matrix.least_delayed_child,child_total_ns=matrix.child_total_ns,activity=refuse,sibling=refuse,environment=refuse,write=refuse,ensure_compilers_inactive=refuse,restore_window=refuse,seal_window=refuse,interval=refuse)
  def load(n,wanted):
   nodes=[x for x in ast.parse(c.data(prefix+n).decode()).body if isinstance(x,ast.FunctionDef) and x.name in wanted];require(len(nodes)==len(wanted),'Original AST functions');exec(compile(ast.Module(body=nodes,type_ignores=[]),n,'exec'),ns);return nodes
  load('scope.py',{'rotations'});load('screen.py',{'gm','configuration','verified_child'});load('row_config.py',{'short_tasks','configuration_for_task','condition_provenance'})
  current=load('sampling.py',{'window','collect'});window=next(x for x in current if x.name=='window');original=next(x for x in ast.parse(c.data(prefix+'original/sampling.py').decode()).body if isinstance(x,ast.FunctionDef) and x.name=='window')
  class Normalize(ast.NodeTransformer):
   def visit_Name(self,node):
    if node.id=='configuration_for_task':node.id='configuration'
    return node
   def visit_Call(self,node):
    self.generic_visit(node)
    if isinstance(node.func,ast.Name) and node.func.id=='configuration' and len(node.args)==3:
     require(isinstance(node.args[2],ast.Name) and node.args[2].id=='task','Exact task-aware config adapter')
     node.args=node.args[:2]
    if isinstance(node.func,ast.Name) and node.func.id=='dict':node.keywords=[k for k in node.keywords if k.arg!='condition']
    return node
  normalized=Normalize().visit(ast.parse(ast.unparse(window))).body[0]
  require(ast.dump(normalized,include_attributes=False)==ast.dump(original,include_attributes=False),'Only two allowed window adapters')
  review=c.doc(prefix+'algorithm-review.json');require(review['complete'] and review['window_after_config_metadata_whitelist_ast_equal'] and review['collect_after_task_contrast_gate_whitelist_ast_equal'] and review['interval_ast_equal'],'Recorded original statistics proof')
  row_module=ModuleType('row_config');row_module.condition_provenance=ns['condition_provenance'];sys.modules['row_config']=row_module
  replayed=ns['collect'](plan,frozen,True);require(replayed==result,'Exact original collect replay result')
  windows=[n for n in observed if n.startswith('timing/') and n.endswith('/window.json')];raw=[n for n in observed if n.startswith('timing/') and n.endswith('.json') and not n.endswith('/window.json')];require(len(windows)==140 and len(raw)==1260,'Exact140x9 raw children')
  for n in windows:
   folder=Path(n).parent
   for f in (material/folder).iterdir():require(sha_file(f)==sha_file(material/'sealed-windows'/f.relative_to(material/'timing')),'All sealed/raw window identities')
  require(summary['raw_sha256']=={n:c.sha(prefix+n) for n in sorted(raw)},'1260 raw SHA inventory')
  for n in raw:
   d=c.doc(prefix+n);require(hashlib.sha256(d['stderr'].encode()).hexdigest()==d['stderr_sha256'],'Raw stderr SHA')
  completed={n:r for n,r in result['rows'].items() if 'ratios' in r};require(len(completed)==7 and all(r['ratios'][k]>=.98 for r in completed.values() for k in ('admission/main','admission/ring')),'Seven completed controls >=.98')
  require(completed['zstd_nci_1048576_19_prepared']['ratios']['admission/main']==1.0490132747820637 and completed['zstd_mozilla_1048576_3_prepared']['ratios']['admission/ring']==1.0768043004457415,'Exact original completed row ratios')
 finally:
  sys.path.pop(0)
  for n in modules:
   sys.modules.pop(n,None)
   if previous[n] is not None:sys.modules[n]=previous[n]
 return dict(timing_actual_returncode=2,timing_windows=140,timing_children=1260,after_guard_verified=1260,qualified_windows=21,completed_rows=7,missing_rows=7,immutable_pins=599,guards=len(guards),foreign_wait_events=0,overlap_events=0,signals=0,readonly_replay_returncode=0,original_collect_result_equal=True,window_ast_allowed_adapters_only=True,full_scope_target_gm=None,full_scope_target_ci95=None,full_control_floor=None,scope_gates_evaluable=False,original_incomplete_performance_pass=False)
