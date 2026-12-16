"""Offline admission evidence verification: no compiler, codec, sampler or signals."""
import argparse,hashlib,importlib.util,json,os,sys,tempfile
from pathlib import Path
from types import SimpleNamespace
from archive_io import require,read,identity,checksums,unpack,safe
CANONICAL='c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'
SOURCE=dict(main='42f76cac7f2f03b42862f7b45eafa6fb35e077a85bf61385419a132f2df021b9',ring='55f8a8a303fcc26e601195fa6b5005fc7d5d2275d416b3a55a940bba346d9681',admission='7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6',failed='f305dee18a6f27f82b81b5bc4a87a78ad1552603f9c0027772413820abadc818')

def load(name,path):
 spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m

def payload(root,manifest,metadata,dependency):
 shared=dependency['shared'];files=manifest['files'];blobs=manifest['blobs']
 require(manifest['schema']=='vort.admission-evidence-manifest.v1' and manifest['adopted'] is False and manifest['leadership_claim'] is False and manifest['full_scope_gm_ci_computed'] is False,'Archive claim scope')
 require(manifest['dependency_shared_blobs']==metadata['dependency']['provided_blobs'] and len(files)==metadata['logical_files'],'Shared/logical map')
 require(set(shared)=={h for h,d in blobs.items() if d['location']=='medium'} and {p.name for p in (root/'blobs').iterdir()}=={h for h,d in blobs.items() if d['location']=='local'},'Exact blob membership')
 for h,d in blobs.items():
  require(len(h)==64 and all(x in '0123456789abcdef' for x in h),'Invalid digest')
  p=Path(shared[h]['path']) if d['location']=='medium' else root/'blobs'/h
  require(identity(p)==dict(bytes=d['bytes'],sha256=h),'All local/shared payload hashes')
 for n,d in files.items():safe(n);require(d==dict(blob=d['sha256'],bytes=blobs[d['blob']]['bytes'],sha256=d['sha256']),'Logical file identity')
 def data(n):
  h=files[n]['blob'];return (Path(shared[h]['path']) if blobs[h]['location']=='medium' else root/'blobs'/h).read_bytes()
 c=SimpleNamespace(root=root,manifest=manifest,data=data,doc=lambda n:json.loads(data(n)),sha=lambda n:files[n]['sha256'])
 states=manifest['source_states'];require(set(states)=={'main','ring','admission','failed','draft'},'Exact five source roles')
 for r,s in states.items():
  body={k:v for k,v in s.items() if k!='digest'};require(hashlib.sha256(json.dumps(body,sort_keys=True).encode()).hexdigest()==s['digest']==metadata['source_digests'][r],'Original source inventory digest')
  if r in SOURCE:require(s['digest']==SOURCE[r],'Exact source version')
  require(len(s['dependency']['sha256'])==18,'Vail18')
  for n,h in s['sha256'].items():require(c.sha('source/'+r+'/'+safe(n))==h,'Complete source map bytes')
  for n,h in s['dependency']['sha256'].items():require(c.sha('vail/'+r+'/'+safe(n))==h,'Vail bytes')
 require([len(states[r]['sha256']) for r in ('main','ring','admission','failed','draft')]==[3319,3328,3333,3333,3333],'Source inventories complete')
 require(states['main']['sha256']==dependency['metadata_members']['plan.json']['source_states']['current']['sha256'],'Main3c bytes equal canonical409')
 require(all(s['dependency']['sha256']==states['main']['dependency']['sha256'] for s in states.values()),'Same Vail bytes')
 for a,b,size in (('main','ring',10),('ring','admission',11),('failed','admission',3),('ring','draft',11)):
  changed=[n for n in sorted(set(states[a]['sha256'])|set(states[b]['sha256'])) if states[a]['sha256'].get(n)!=states[b]['sha256'].get(n)];require(changed==manifest['source_changes'][a+'_to_'+b] and len(changed)==size,'Exact source layer membership')
 from producer_verify import IMAGES,verify as producer
 for r,h in IMAGES.items():require(c.sha('images/'+r+'.elf')==h==manifest['images'][r]['sha256'],'Exact RF image')
 for original,d in manifest['immutable'].items():require(c.sha(d['logical'])==d['sha256'] and files[d['logical']]['bytes']==d['bytes'],'Immutable source/fixture/reference bytes')
 origin=c.doc('main-origin/provenance.json');build=c.doc('main-origin/frozen-baseline-build.json')
 require(origin['source_digests']['current']==dependency['metadata_members']['plan.json']['source_states']['current']['digest'] and origin['probes']['current']['sha256']==IMAGES['main'] and build['result']['exit_code']==0,'Original main ELF source/build origin')
 ring=c.doc('ring-origin/release/terminal.json');require(ring['exit_code']==0 and ring['source_digest']==SOURCE['ring'] and ring['elf']['sha256']==IMAGES['ring'] and c.doc('ring-origin/release/source-before.json')==c.doc('ring-origin/release/source-after.json')==states['ring'],'Original Ring RF source/build origin')
 result=producer(c)
 import public_verify,timing_verify
 result.update(public_verify.verify(c));result.update(timing_verify.verify(c))
 result.update(verified=True,offline_only=True,codec_processes_launched=0,source_files={r:len(s['sha256']) for r,s in states.items()},vail_files=18,source_digests={r:s['digest'] for r,s in states.items()},adopted=False,leadership_claim=False)
 return result

def verify_gate(package,metadata,manifest,result):
 gate=read(package/'fullgate-manifest.json');require(gate['schema']=='vort.admission-fullgate-supplement.v1','Fullgate supplement schema')
 for n,d in gate['files'].items():require(identity(package/safe(n))==d,'Every captured fullgate file SHA')
 t=read(package/'fullgate-terminal.json');before=read(package/'fullgate-source-before.json');after=read(package/'fullgate-source-after.json')
 require(t['waited_terminal'] and t['exit_code']==t['child_returncode'] and (package/'fullgate-exit').read_text().strip()==str(t['exit_code']),'Existing fullgate actual terminal')
 require(before==after==manifest['source_states']['admission'] and t['source_digest']==SOURCE['admission'] and t['source_equal'] and t['release_elf_unchanged'] and t['release_elf_sha256']==manifest['images']['admission']['sha256'],'Gate frozen7f bytes/source/ELF')
 require(t['argv']==read(package/'fullgate-argv.json') and t['argv'][:8]==['taskset','-c','1-6,9-14','zig','build','-j12','test','check'] and 'check-wasm' in t['argv'],'Existing full native/WASI gate command')
 for stream in ('stdout','stderr'):require(t[stream+'_sha256']==identity(package/('fullgate-'+stream))['sha256'],'Gate original raw stdio')
 require(t['recorder_sha256']==identity(package/'fullgate-recorder.py')['sha256'],'Original gate recorder')
 result['full_library_gate_actual_returncode']=t['exit_code'];result['full_library_gate_source_digest']=t['source_digest'];result['fullgate_captured_existing_only']=True

def verify_checkpoint(package,manifest,result):
 checkpoint=read(package/'checkpoint-identity.json')
 require(checkpoint['origin_source_digest']==SOURCE['admission'] and checkpoint['source_bytes_equal'] and checkpoint['dependency_bytes_equal'] and checkpoint['production_adoption'] is False,'Independent checkpoint byte identity')
 require(checkpoint['committed_source']['sha256']==manifest['source_states']['admission']['sha256'] and checkpoint['committed_source']['dependency']['sha256']==manifest['source_states']['admission']['dependency']['sha256'],'Checkpoint3333/Vail18 equal original bytes')
 result['independent_checkpoint_commit']=checkpoint['commit'];result['checkpoint_timing_source_unchanged']=True

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--package',type=Path,default=Path(__file__).resolve().parent);p.add_argument('--dependency',type=Path);p.add_argument('--scratch',type=Path);p.add_argument('--base-only',action='store_true');a=p.parse_args();os.sched_setaffinity(0,{0})
 package=a.package.resolve();checksums(package);metadata=read(package/'archive.json');require(metadata['schema']=='vort.admission-evidence-archive.v1' and metadata['adopted'] is False and metadata['leadership_claim'] is False and metadata['full_scope_gm_ci_computed'] is False,'Metadata claims')
 dep=a.dependency.resolve() if a.dependency else package.parent/metadata['dependency']['package_name'];require(metadata['dependency']['archive_sha256']==CANONICAL and identity(dep/'archive.json')['sha256']==metadata['dependency']['manifest_sha256'],'Canonical Medium pin')
 parent=a.scratch.resolve() if a.scratch else package
 with tempfile.TemporaryDirectory(prefix='.scratch-admission-',dir=parent) as tmp:
  temporary=Path(tmp);allowed=(package,dep,temporary)
  def audit(event,args):
   if event in ('subprocess.Popen','os.system','os.kill','signal.pidfd_send_signal','os.exec','os.posix_spawn'):raise RuntimeError('Offline admission verifier forbids execution/signals')
   if event=='open' and args and isinstance(args[0],(str,bytes)):
    q=Path(os.fsdecode(args[0]))
    if q.is_absolute() and str(q).startswith(('/home/passchaos/project-z/','/tmp/vort-')):require(any(q==r or r in q.parents for r in allowed),'Offline verifier forbids original live reads')
  sys.addaudithook(audit)
  provider=load('admission_canonical_provider',package/'pilot-dependency.py');provided=metadata['dependency']['provided_blobs'];dependency=provider.load_dependency(dep,temporary/'medium',set(provided),provided)
  root,manifest,_=unpack(package,temporary,metadata);result=payload(root,manifest,metadata,dependency)
  if a.base_only:
   result.update(fullgate_status='pending-not-examined',full_library_gate_pending=True,full_library_gate_actual_returncode=None)
  else:
   require((package/'fullgate-manifest.json').is_file(),'Default verification requires captured true fullgate files')
   verify_gate(package,metadata,manifest,result)
   result['full_library_gate_pending']=False
  verify_checkpoint(package,manifest,result)
  result.update(delta_archive_sha256=metadata['archive']['sha256'],indexed_payload_members=metadata['files'],logical_files=metadata['logical_files'],local_blobs=metadata['local_blob_count'],shared_blobs=metadata['shared_blob_count'],dependency_verification=dependency['verification'])
  print(json.dumps(result,sort_keys=True),flush=True)
 return 0
if __name__=='__main__':raise SystemExit(main())
