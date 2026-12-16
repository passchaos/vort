"""Build a Dense-only delta archive referencing the immutable canonical Medium blobs."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import tarfile

PACKAGE=Path(__file__).resolve().parent
MEDIUM=PACKAGE.parent/'zstd-medium-adoption-20261216'
DENSE=Path('/tmp/vort-zstd-dense-shortcopy-pilot-20261216')
MANAGED=Path('/tmp/vort-zstd-dense-shortcopy-managed-20261217')
WORKER=Path('/home/passchaos/project-z/vort-zstd-dense-shortcopy-20261216/experiment')
CANONICAL='c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'

def read(p):return json.loads(Path(p).read_bytes())
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def write(p,value):Path(p).write_text(json.dumps(value,indent=2,sort_keys=True)+'\n')
def require(ok,text):
 if not ok:raise ValueError(text)

def pack():
 os.sched_setaffinity(0,{0})
 dependency=read(MEDIUM/'archive.json');require(dependency['archive']['sha256']==CANONICAL,'Canonical Medium mismatch')
 depindex=read(MEDIUM/'artifact-index.json');bysha={}
 for member,item in depindex.items():
  digest=item['sha256']
  if digest not in bysha or member=='assets/input-blobs/'+digest:bysha[digest]=dict(member=member,**item)
 files={};originals={};blobs={};paths={}
 def add(path,member=None,expected=None):
  path=Path(path);digest=sha(path);size=path.stat().st_size
  require(expected is None or digest==expected,'Pinned input changed: '+str(path))
  require(digest not in blobs or blobs[digest]['bytes']==size,'Content hash/size conflict')
  blobs[digest]=dict(bytes=size,sha256=digest);paths.setdefault(digest,path)
  descriptor=dict(bytes=size,sha256=digest)
  if member is not None:
   require(member not in files,'Duplicate logical member '+member)
   files[member]=descriptor|dict(blob=digest)
   descriptor=descriptor|dict(member=member)
  originals.setdefault(str(path),descriptor)
  return digest
 for prefix,root in (('pilot',DENSE),('managed',MANAGED)):
  for path in sorted(root.rglob('*')):
   if path.is_file() and '__pycache__' not in path.parts and not (prefix=='managed' and path.name.startswith('shortcopy-delta') and path.name.endswith('.tar.xz')):
    add(path,prefix+'/'+str(path.relative_to(root)))
 # Retain original functional metadata, stdout/stderr and final named discoveries.
 wanted=['candidate-source-state.json','frozen-dense-candidate-source-state.json','frozen-dense-control-build-proof.json','green-verification.json','candidate.patch']
 wanted += ['release/'+name for name in ('build-terminal.json','build.argv.json','build.stdout','build.stderr','build.exit','source-before.json','source-after.json','identity.json')]
 wanted += [folder+'/'+name for folder in ('baseline-final','skylake-final') for name in ('discovery.json','discovery.stdout','discovery.stderr','source-before.json','exit','terminal.json','stdout','stderr') if (WORKER/folder/name).is_file()]
 for name in wanted:add(WORKER/name,'worker/experiment/'+name)
 for path in sorted((WORKER/'final-source').rglob('*')):
  if path.is_file():add(path,'worker/experiment/final-source/'+str(path.relative_to(WORKER/'final-source')))
 for folder in ('baseline-final','skylake-final'):
  discovery=read(WORKER/folder/'discovery.json');add(discovery['test_elf']['path'],'worker/experiment/'+folder+'/test.elf',discovery['test_elf']['sha256'])
 plan=read(DENSE/'plan.json');frozen=read(DENSE/'native-frozen.json');worker=read(WORKER/'candidate-source-state.json')
 sources={key:state for key,state in plan['source_states'].items()}
 sources['worker_candidate']=dict(root=str(WORKER.parent),revision=worker['base'],digest=worker['digest'],sha256=worker['sha256'],dependency=worker['vail_inputs'],allowed_delta=worker['delta_from_frozen_boundary'])
 for key,state in sources.items():
  for name,digest in state['sha256'].items():
   source=Path(state['root'])/name
   if key=='worker_candidate' and name in worker['delta_from_frozen_boundary']:source=WORKER/'final-source'/name
   add(source,expected=digest)
   logical=str(Path(state['root'])/name)
   originals[logical]=dict(bytes=blobs[digest]['bytes'],sha256=digest)
  for name,digest in state['dependency']['sha256'].items():add(Path(state['dependency']['root'])/name,expected=digest)
 for image in plan['probes'].values():add(image['path'],expected=image['sha256'])
 identity=read(WORKER/'release/identity.json')
 add(identity['candidate']['path'],expected=identity['candidate']['sha256'])
 for control in identity['controls'].values():add(control['path'],expected=control['sha256'])
 for pin_file in [MANAGED/'preflight/immutable-pins.json',*MANAGED.glob('runs/*/immutable-pins.json')]:
  for original,digest in read(pin_file).items():add(original,expected=digest)
 for fixture in frozen['fixtures']:
  for pk,hk in (('input_path','input_sha256'),('encoded_input_path','encoded_sha256')):add(fixture[pk],expected=fixture[hk])
 for reference in frozen['references'].values():
  for name,digest in reference['file_sha256'].items():add(name,expected=digest)
 # Preserve both exact unchanged control144 raw sets as shared references.
 original=Path('/tmp/vort-medium-adoption-20261216/current-matrix')
 boundary=Path('/tmp/vort-zstd-dense-prepared-pilot-20261216')
 for role,source,old_role in (('main',original,'current'),('boundary',boundary,'combined')):
  for path in sorted((source/'public'/old_role).glob('*.json')):add(path,'pilot/control-public/'+role+'/'+path.name)
  for name in ('plan.json','native-frozen.json','public.json','public-terminal.json','public.exit','public.stdout','public.stderr'):
   add(source/name,'pilot/control-public/'+role+'/'+name)
 # Standalone manifest retains all original paths as inert binding metadata.
 evidence=dict(schema='vort.shortcopy-interrupted-evidence.v1',adopted=False,performance_claims=False,
  finite_scope_complete=False,official_result_present=False,aggregate_target_gm_computed=False,aggregate_ci_computed=False,
  actual_timing_returncode=1,complete_windows=3,partial_windows=1,partial_child_receipts=4,native_attempts=31,last_verified_native=30,
  guard_snapshots=139,external_signals_sent=0,owned_mode='none',source_before_after_equal=True,
  plan_sha256=sha(DENSE/'plan.json'),public_sha256=sha(DENSE/'public.json'),candidate_sha256=plan['probes']['short']['sha256'],
  worker_source_digest=worker['digest'],worker_patch_sha256=sha(WORKER/'candidate.patch'),
  full_gate_provenance='Coordinator confirmed original Medium source fullgate0 separately; no new Densefullgate was performed; canonical captured null remains unchanged')
 temporary=PACKAGE/'.build';temporary.mkdir(exist_ok=True)
 write(temporary/'evidence.json',evidence);add(temporary/'evidence.json','evidence.json')
 shared={digest:bysha[digest] for digest in blobs if digest in bysha}
 local={digest:item for digest,item in blobs.items() if digest not in shared}
 manifest=dict(schema='vort.shortcopy-shared-delta.v1',files=files,originals=originals,sources=sources,blobs=blobs,
  local_blobs=local,dependency_shared_blobs=shared,scope=plan['scope'],evidence=evidence)
 write(temporary/'manifest.json',manifest)
 archive=temporary/'raw.tar.xz';index={}
 with tarfile.open(archive,'x:xz',preset=4) as t:
  for name,path in [('manifest.json',temporary/'manifest.json')]+[('blobs/'+digest,paths[digest]) for digest in sorted(local)]:
   data=path.read_bytes();index[name]=dict(bytes=len(data),sha256=hashlib.sha256(data).hexdigest());member=tarfile.TarInfo(name);member.size=len(data);t.addfile(member,io.BytesIO(data))
  data=(json.dumps(index,indent=2,sort_keys=True)+'\n').encode();member=tarfile.TarInfo('artifact-index.json');member.size=len(data);t.addfile(member,io.BytesIO(data))
 archive_identity=dict(bytes=archive.stat().st_size,sha256=sha(archive));parts=[]
 with archive.open('rb') as source:
  number=0
  while data:=source.read(64<<20):
   name=f'raw.tar.xz.part{number:03d}';(PACKAGE/name).write_bytes(data);parts.append(dict(name=name,bytes=len(data),sha256=hashlib.sha256(data).hexdigest()));number+=1
 metadata=dict(schema='vort.shortcopy-delta-archive.v1',archive=archive_identity,files=len(index),logical_files=len(files),
  blob_count=len(blobs),local_blob_count=len(local),shared_blob_count=len(shared),local_blob_bytes=sum(x['bytes'] for x in local.values()),
  dependency=dict(package_name=MEDIUM.name,archive_sha256=CANONICAL,manifest_sha256=sha(MEDIUM/'archive.json'),provided_blobs=shared),
  distribution=dict(parts=parts,part_max_bytes=64<<20),adopted=False,performance_pass=False,actual_timing_returncode=1,
  official_result_present=False,aggregate_target_gm_computed=False,aggregate_ci_computed=False)
 write(PACKAGE/'archive.json',metadata);write(PACKAGE/'manifest.json',manifest);write(PACKAGE/'evidence.json',evidence)
 # Keep only scratch whole bytes; repository distribution consists solely of <=64MiB parts.
 whole=Path('/tmp/vort-zstd-dense-shortcopy-managed-20261217')/('shortcopy-delta-'+archive_identity['sha256'][:12]+'.tar.xz')
 require(not whole.exists(),'Refusing to overwrite canonical Dense delta');shutil.move(archive,whole)
 print(json.dumps(dict(packed=True,**{k:metadata[k] for k in ('archive','logical_files','blob_count','local_blob_count','shared_blob_count','local_blob_bytes')},whole=str(whole)),sort_keys=True),flush=True)

if __name__=='__main__':pack()
