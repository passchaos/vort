"""Pack only frozen admission bytes and recorded evidence; never run native code."""
import hashlib, io, json, os, shutil, tarfile
from pathlib import Path
ROOT=Path(__file__).resolve().parent
MEDIUM=ROOT.parent/'zstd-medium-adoption-20261216'
PROTO=Path('/home/passchaos/project-z/vort-zstd-cache-admission-20261217')
EXP=PROTO/'experiment'
PUBLIC=Path('/tmp/vort-zstd-cache-admission-pilot-20261217')
MANAGED=Path('/tmp/vort-zstd-cache-admission-managed-20261217')
PART_MAX=64<<20

def read(p):return json.loads(Path(p).read_bytes())
def ident(data):return dict(bytes=len(data),sha256=hashlib.sha256(data).hexdigest())
def write(p,v):Path(p).write_text(json.dumps(v,sort_keys=True,indent=2)+'\n')
def sums():
 (ROOT/'SHA256SUMS').write_text(''.join(ident(p.read_bytes())['sha256']+'  '+p.name+'\n' for p in sorted(ROOT.iterdir()) if p.is_file() and p.name!='SHA256SUMS'))

def main():
 os.sched_setaffinity(0,{0})
 stage=ROOT/'.packing';stage.mkdir(exist_ok=False);payload=stage/'payload';(payload/'blobs').mkdir(parents=True)
 index=read(MEDIUM/'artifact-index.json');by_hash={}
 for n,d in index.items():
  h=d['sha256']
  if h not in by_hash or n=='assets/input-blobs/'+h:by_hash[h]=dict(member=n,**d)
 blobs,files,shared={},{},{}
 def add(name,data=None,digest=None):
  if data is None:
   d=by_hash[digest];item=dict(bytes=d['bytes'],sha256=digest)
  else:
   item=ident(data)
   if digest is not None:assert item['sha256']==digest,name
  h=item['sha256']
  if h in by_hash:
   assert by_hash[h]['bytes']==item['bytes'];shared[h]=by_hash[h];location='medium'
  else:
   q=payload/'blobs'/h
   if not q.exists():q.write_bytes(data)
   location='local'
  blobs[h]=dict(bytes=item['bytes'],location=location)
  if name in files:assert files[name]==dict(blob=h,**item)
  else:files[name]=dict(blob=h,**item)
  return item
 overlay=read(EXP/'ring-overlay.json')
 frozen=read(EXP/'frozen-source/source-state.json')
 draft=read(EXP/'draft-metadata-only/source-state.json')
 failed=read(EXP/'failed-source/original-source-state.json')
 states=dict(main=overlay['base_source'],ring=overlay['frozen_source'],admission=frozen['source'],failed=failed,draft=draft['source'])
 for role,state in states.items():
  for name,h in state['sha256'].items():
   logical='source/'+role+'/'+name
   if h in by_hash:add(logical,digest=h);continue
   candidates=[]
   if role=='failed':candidates.append(EXP/'failed-source'/name)
   if role=='draft':candidates.append(EXP/'draft-metadata-only'/name)
   if role in ('admission','failed'):candidates.append(EXP/'frozen-source'/name)
   candidates += [Path(states['ring']['root'])/name,Path(state['root'])/name]
   data=next((q.read_bytes() for q in candidates if q.is_file() and ident(q.read_bytes())['sha256']==h),None)
   assert data is not None,(role,name,h);add(logical,data,h)
  for name,h in state['dependency']['sha256'].items():
   logical='vail/'+role+'/'+name
   add(logical,digest=h) if h in by_hash else add(logical,(Path(state['dependency']['root'])/name).read_bytes(),h)
 for directory in ('final-baseline','final-skylake','final-baseline-attempt-2','final-skylake-attempt-2','release','stack-256k','diagnostic-1'):
  for q in sorted((EXP/directory).iterdir()):
   if q.is_file():add('producer/'+directory+'/'+q.name,q.read_bytes())
 for directory in ('frozen-source','draft-metadata-only','failed-source'):
  for q in sorted((EXP/directory).rglob('*')):
   if q.is_file():add('producer/'+directory+'/'+str(q.relative_to(EXP/directory)),q.read_bytes())
 for q in sorted(EXP.glob('*.py')):add('producer/'+q.name,q.read_bytes())
 add('producer/ring-overlay.json',(EXP/'ring-overlay.json').read_bytes())
 add('producer/diagnostic-observation.json',json.dumps(dict(actual_returncode=1,provenance='coordinator-reported original tool terminal; no original terminal JSON exists',original_terminal_present=False),sort_keys=True).encode())
 images={}
 image_paths=dict(main=Path('/tmp/vort-medium-adoption-20261216/baseline-frozen/bin/vort-decode-compare'),ring=Path('/tmp/vort-zstd-ring-cache-pilot-20261217/bin/ring.elf'),admission=PROTO/'experiment/release/install/bin/vort-decode-compare')
 for role,q in image_paths.items():images[role]=dict(original_path=str(q),logical='images/'+role+'.elf',**add('images/'+role+'.elf',q.read_bytes()))
 for role in ('baseline','skylake'):
  d=read(EXP/('final-'+role+'-attempt-2')/'discovery.json');q=Path(d['test_elf']['path']);add('images/'+role+'-tests.elf',q.read_bytes(),d['test_elf']['sha256'])
  d=read(EXP/('final-'+role)/'image-preservation.json')[0];q=Path(d['preserved_path']);add('images/'+role+'-failed-tests.elf',q.read_bytes(),d['sha256'])
 for q in (Path('/tmp/vort-medium-adoption-20261216/frozen-baseline-build.json'),Path('/tmp/vort-medium-adoption-20261216/provenance.json')):add('main-origin/'+q.name,q.read_bytes())
 ring_exp=Path(states['ring']['root'])/'experiment'
 for q in sorted((ring_exp/'release').iterdir()):
  if q.is_file():add('ring-origin/release/'+q.name,q.read_bytes())
 for q in sorted(PUBLIC.rglob('*')):
  if q.is_file() and 'bin' not in q.relative_to(PUBLIC).parts and '__pycache__' not in q.parts:add('public/'+str(q.relative_to(PUBLIC)),q.read_bytes())
 controls={}
 for original,d in read(PUBLIC/'controls-replay.json')['reports'].items():
  logical='controls/'+d['sha256']+'.json';add(logical,Path(original).read_bytes(),d['sha256']);controls[original]=dict(logical=logical,**d)
 raw_archive=(MANAGED/'managed-raw.tar.gz').read_bytes();add('managed-origin/managed-raw.tar.gz',raw_archive,'90f9295bc9cc825e931bc3ce06203783819d9032d0ba47039eeeca67c8430e6c')
 managed_index=read(MANAGED/'archive-manifest.json')
 for name in ('archive-manifest.json','archive-terminal.json','SHA256SUMS'):add('managed-origin/'+name,(MANAGED/name).read_bytes())
 managed_files,aliases={},{}
 with tarfile.open(fileobj=io.BytesIO(raw_archive),mode='r:gz') as bundle:
  for m in bundle:
   assert (m.isfile() or m.islnk()) and not m.issparse() and not m.name.startswith('/') and all(p not in ('','..','.') for p in m.name.split('/')) and m.name not in managed_files
   if m.islnk():assert m.linkname in managed_files;aliases[m.name]=m.linkname
   raw=bundle.extractfile(m).read();expected=managed_index['files'].get(m.name)
   if expected is None:assert m.name=='archive-manifest.json';expected=ident((MANAGED/'archive-manifest.json').read_bytes())
   item=add('managed/'+m.name,raw,expected['sha256']);assert item==expected;managed_files[m.name]=item
 assert set(managed_files)==set(managed_index['files'])|{'archive-manifest.json'}
 run=next((MANAGED/'runs').iterdir()).name
 pins={};logical_by_hash={d['sha256']:n for n,d in files.items()}
 for original,h in read(MANAGED/'runs'/run/'immutable-pins.json').items():
  if h not in logical_by_hash:
   name='pins/'+h;add(name,Path(original).read_bytes(),h);logical_by_hash[h]=name
  pins[original]=dict(logical=logical_by_hash[h],sha256=h)
 immutable={}
 for d in ('final-baseline','final-skylake','final-baseline-attempt-2','final-skylake-attempt-2','release'):
  for original,item in read(EXP/d/'immutable-before.json').items():
   if original in immutable:assert immutable[original]['sha256']==item['sha256']
   logical='immutable/'+item['sha256']
   add(logical,digest=item['sha256']) if item['sha256'] in by_hash else add(logical,Path(original).read_bytes(),item['sha256'])
   immutable[original]=dict(logical=logical,**item)
 # Full fixture bytes are shared; public and managed manifests carry the exact108-file map.
 frozen_public=read(PUBLIC/'native-frozen.json')
 for fixture in frozen_public['fixtures']:
  for pk,hk,bk in (('input_path','input_sha256','input_bytes'),('encoded_input_path','encoded_sha256','encoded_bytes')):
   logical='immutable/'+fixture[hk];add(logical,digest=fixture[hk]) if fixture[hk] in by_hash else add(logical,Path(fixture[pk]).read_bytes(),fixture[hk]);immutable[fixture[pk]]=dict(logical=logical,bytes=fixture[bk],sha256=fixture[hk])
 for ref in frozen_public['references'].values():
  for original,h in ref['file_sha256'].items():
   logical='immutable/'+h;item=add(logical,digest=h) if h in by_hash else add(logical,Path(original).read_bytes(),h);immutable[original]=dict(logical=logical,**item)
 changes={a+'_to_'+b:[n for n in sorted(set(states[a]['sha256'])|set(states[b]['sha256'])) if states[a]['sha256'].get(n)!=states[b]['sha256'].get(n)] for a,b in (('main','ring'),('ring','admission'),('failed','admission'),('ring','draft'))}
 manifest=dict(schema='vort.admission-evidence-manifest.v1',files=files,blobs=blobs,source_states=states,source_changes=changes,images=images,controls=controls,immutable=immutable,managed_files=managed_files,managed_aliases=aliases,managed_run=run,pins=pins,dependency_shared_blobs=shared,adopted=False,leadership_claim=False,full_scope_gm_ci_computed=False)
 write(payload/'manifest.json',manifest)
 idx={str(q.relative_to(payload)):ident(q.read_bytes()) for q in sorted(payload.rglob('*')) if q.is_file()};write(payload/'artifact-index.json',idx)
 whole=stage/'raw.tar.xz'
 with tarfile.open(whole,'w:xz',preset=3) as bundle:
  for q in sorted(payload.rglob('*')):
   if q.is_file():
    raw=q.read_bytes();m=tarfile.TarInfo(str(q.relative_to(payload)));m.size,m.mtime,m.mode=len(raw),0,0o644;bundle.addfile(m,io.BytesIO(raw))
 parts=[]
 with whole.open('rb') as f:
  while raw:=f.read(PART_MAX):
   name=f'raw.tar.xz.part{len(parts):03d}';(ROOT/name).write_bytes(raw);parts.append(dict(name=name,**ident(raw)))
 meta=dict(schema='vort.admission-evidence-archive.v1',archive=ident(whole.read_bytes()),distribution=dict(format='split-xz',part_max_bytes=PART_MAX,parts=parts),files=len(idx),logical_files=len(files),local_blob_count=sum(d['location']=='local' for d in blobs.values()),shared_blob_count=len(shared),manifest_sha256=ident((payload/'manifest.json').read_bytes())['sha256'],dependency=dict(package_name=MEDIUM.name,archive_sha256=read(MEDIUM/'archive.json')['archive']['sha256'],manifest_sha256=ident((MEDIUM/'archive.json').read_bytes())['sha256'],provided_blobs=shared),source_digests={r:s['digest'] for r,s in states.items()},adopted=False,leadership_claim=False,full_scope_gm_ci_computed=False)
 write(ROOT/'archive.json',meta);write(ROOT/'manifest.json',manifest);shutil.rmtree(stage);sums();print(json.dumps({k:meta[k] for k in ('archive','distribution','files','logical_files','local_blob_count','shared_blob_count')},indent=2))
if __name__=='__main__':main()
