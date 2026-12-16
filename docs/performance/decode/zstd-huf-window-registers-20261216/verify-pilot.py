"""Offline integrity replay of an interrupted pilot; never executes codecs."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path,PurePosixPath
import shutil
import struct
import sys
import tarfile
import tempfile

CANONICAL_MEDIUM='c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'
PLAN_SHA='183c92df7ed8e587468aae6c478bd3eb72f5dae3af7c9c2ebac7476e0a23dd16'
PINNED_IMAGES={'cursor':'f9f9e474d1638359792f8374c98da5340963104aefe1071045cf42a60aa282ea',
               'registers':'76d65550b90e5fd36649c27c360a708156aabb8409d2772a706a880755c805b9',
               'medium':'104c485888bf73143a81dd98fffd7d7d33a0f605fb1255ba1c55aa237b261052'}
INPUTS=('src','tools','build','build.zig','build.zig.zon')

def require(ok,text):
 if not ok:raise ValueError(text)
def read(p):return json.loads(Path(p).read_bytes())
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def digest(x):return hashlib.sha256(json.dumps(x,sort_keys=True).encode()).hexdigest()
def safe_name(name):
 p=PurePosixPath(name);require(not p.is_absolute() and '..' not in p.parts and str(p)==name,'Unsafe member '+name)
 return p

def import_file(name,path):
 spec=importlib.util.spec_from_file_location(name,path);module=importlib.util.module_from_spec(spec)
 spec.loader.exec_module(module);return module

def unpack_pilot(package,root,metadata):
 canonical=root.parent/'pilot-canonical.tar.xz'
 parts=metadata['distribution']['parts'];require(bool(parts),'Missing distribution parts')
 with canonical.open('xb') as out:
  for item in parts:
   p=package/item['name'];safe_name(item['name'])
   require(p.stat().st_size==item['bytes'] and item['bytes']<=67108864 and sha(p)==item['sha256'],'Part mismatch')
   with p.open('rb') as f:shutil.copyfileobj(f,out,1<<20)
 require(canonical.stat().st_size==metadata['archive']['bytes'] and sha(canonical)==metadata['archive']['sha256'],'Canonical pilot mismatch')
 seen={}
 with tarfile.open(canonical,'r:xz') as bundle:
  for member in bundle:
   safe_name(member.name);require(member.isfile() and member.name not in seen,'Unsafe/duplicate pilot member')
   require(member.size<=512<<20,'Oversized member');p=root/member.name;p.parent.mkdir(parents=True,exist_ok=True)
   with bundle.extractfile(member) as f,p.open('xb') as out:shutil.copyfileobj(f,out,1<<20)
   seen[member.name]={'bytes':member.size,'sha256':sha(p)}
 index=read(root/'artifact-index.json')
 require(set(seen)==set(index)|{'artifact-index.json'} and len(index)==metadata['files'],'Pilot file set mismatch')
 for name,item in index.items():require(seen[name]=={k:item[k] for k in ('bytes','sha256')},'Pilot member mismatch '+name)
 return index

class OfflinePath(PurePosixPath):
 def resolve(self,*a,**k):return self

def elf_inventory(data,original):
 require(data[:6]==b'\x7fELF\x02\x01','Invalid ELF')
 shoff=struct.unpack_from('<Q',data,40)[0];shsize,shnum,shstrings=struct.unpack_from('<HHH',data,58)
 heads=[struct.unpack_from('<IIQQQQIIQQ',data,shoff+i*shsize) for i in range(shnum)]
 n=heads[shstrings];names=data[n[4]:n[4]+n[5]];sections=[]
 for h in heads:
  if not h[2]&2:continue
  name=names[h[0]:].split(b'\0',1)[0].decode();raw=bytes(h[5]) if h[1]==8 else data[h[4]:h[4]+h[5]]
  sections.append(dict(name=name,type=h[1],flags=h[2],address=h[3],offset=h[4],size=h[5],alignment=h[8],sha256=hashlib.sha256(raw).hexdigest()))
 phoff=struct.unpack_from('<Q',data,32)[0];phsize,phnum=struct.unpack_from('<HH',data,54);loads=[]
 for i in range(phnum):
  h=struct.unpack_from('<IIQQQQQQ',data,phoff+i*phsize)
  if h[0]==1:loads.append(dict(type=h[0],flags=h[1],offset=h[2],address=h[3],physical_address=h[4],file_size=h[5],memory_size=h[6],alignment=h[7],sha256=hashlib.sha256(data[h[2]:h[2]+h[5]]).hexdigest()))
 return dict(path=original,exists=True,sha256=hashlib.sha256(data).hexdigest(),file_bytes=len(data),alloc_sections=sections,load_segments=loads,nobits_policy='zero initialized virtual bytes')

def verify_payload(root,metadata,dependency):
 plan,frozen=read(root/'pilot/plan.json'),read(root/'pilot/native-frozen.json')
 require(sha(root/'pilot/plan.json')==PLAN_SHA==metadata['plan_sha256'],'Original plan changed')
 require(plan['manifest_sha256']==sha(root/'pilot/native-frozen.json'),'Native manifest mismatch')
 require(plan['scope']==metadata['scope'],'Scope changed')
 evidence=read(root/'evidence.json')
 require(evidence['actual_pilot_returncode']==1 and evidence['v1_returncode']==1 and not evidence['finite_scope_complete'],'True interrupted exit1 required')
 require(not evidence['aggregate_ci_computed'] and not evidence['aggregate_target_gm_computed'] and not evidence['performance_claims'] and not evidence['adopted'],'Incomplete scope cannot yield performance claims')
 require(not any(k in evidence for k in ('target_ci95','target_gm','overall_ci95','overall_gm')),'Unexpected aggregate metric')
 require(not evidence['eligibility_policy_changed'] and not evidence['resampling'],'Eligibility/sample policy changed')
 blobs=read(root/'blob-index.json');paths=read(root/'original-paths.json');git=read(root/'source-git.json')
 shared=dependency['shared'];cache={}
 def blob(d):
  require(d in blobs,'Unknown requested blob')
  p=root/'blobs'/d
  if not p.exists():
   require(d in shared,'Missing dependency blob '+d);p=Path(shared[d]['path'])
  if d not in cache:
   require(p.stat().st_size==blobs[d]['bytes'] and sha(p)==d,'Blob mismatch '+d);cache[d]=p
  return cache[d]
 for d in blobs:blob(d)
 def original(p):
  entry=paths[p]
  result=root/entry['member'] if entry['kind']=='record' else blob(entry['sha256'])
  require(result.stat().st_size==entry['bytes'] and sha(result)==entry['sha256'],'Original binding mismatch')
  return result
 for p in paths:original(p)

 # Verify complete work/index/HEAD byte inventories using Git object bytes.
 objects=git['objects']
 for oid,item in objects.items():
  data=blob(item['sha256']).read_bytes()
  require(hashlib.sha1(f"{item['type']} {len(data)}\0".encode()+data).hexdigest()==oid,'Git object mismatch')
 def tree(oid):
  item=objects[oid];require(item['type']=='tree','Expected tree object');data=blob(item['sha256']).read_bytes();pos=0;out={}
  while pos<len(data):
   end=data.index(b'\0',pos);mode,name=data[pos:end].split(b' ',1);child=data[end+1:end+21].hex();pos=end+21
   out[name.decode()]=(mode.decode(),child)
  return out
 def walk(prefix,oid,out):
  for name,(mode,child) in tree(oid).items():
   p=prefix+'/'+name
   if mode=='40000':walk(p,child,out)
   else:out[p]=dict(mode=mode,oid=child,type='blob')
 source_counts={}
 for role,state in plan['source_states'].items():
  require(state['digest']==digest({k:v for k,v in state.items() if k!='digest'}),'Source digest mismatch')
  files=git['source_files'][role];require(set(files)==set(state['sha256']),'Complete source file set changed')
  for name,d in state['sha256'].items():require(files[name]['sha256']==d and blob(d).is_file(),'Source bytes missing')
  for d in state['dependency']['sha256'].values():blob(d)
  head=git['roles'][role];require(head['revision']==state['revision'],'Source head changed')
  commit=blob(objects[head['revision']]['sha256']).read_bytes();require(objects[head['revision']]['type']=='commit','Expected commit')
  require(commit.splitlines()[0].decode()=='tree '+head['root_tree'],'HEAD tree mismatch')
  top=tree(head['root_tree']);scoped={}
  for name in INPUTS:
   mode,oid=top[name]
   if mode=='40000':walk(name,oid,scoped)
   else:scoped[name]=dict(mode=mode,oid=oid,type='blob')
  require(scoped==head['scoped_files'],'Source HEAD path map changed')
  for name,item in state['indexed_inputs'].items():
   require(objects[item['blob']]['type']=='blob','Missing indexed source object')
  staged=sorted(n for n in set(scoped)|set(state['indexed_inputs']) if
                (scoped.get(n,{}).get('oid'),scoped.get(n,{}).get('mode'))!=
                (state['indexed_inputs'].get(n,{}).get('blob'),state['indexed_inputs'].get(n,{}).get('mode')))
  require(staged==sorted(state['staged_inputs']),'Staged inputs changed')
  unstaged=sorted(n for n,item in state['indexed_inputs'].items() if
                  (files[n]['git_work_oid'],files[n]['git_work_mode'])!=(item['blob'],item['mode']))
  require(unstaged==sorted(state['unstaged_inputs']),'Unstaged inputs changed')
  source_counts[role]=len(files)
 for role,image in plan['probes'].items():
  require(image['sha256']==PINNED_IMAGES[role],'Wrong role image')
  actual=elf_inventory(blob(image['sha256']).read_bytes(),image['path'])
  require(actual==plan['input_snapshot']['elf_inventory'][role],'ELF before/after inventory changed')
 require(plan['source_states']==plan['input_snapshot']['source_states'],'Input snapshot source states mismatch')
 for entry in plan['build_bindings'].values():require(sha(original(entry['path']))==entry['sha256'],'Actual build binding changed')
 require(len(frozen['fixtures'])==72 and len(frozen['tasks'])==144,'Fixture/task scope changed')
 fixture_paths=set()
 for f in frozen['fixtures']:
  for field,hfield,sfield in [('input_path','input_sha256','input_bytes'),('encoded_input_path','encoded_sha256','encoded_bytes')]:
   p=blob(f[hfield]);require(p.stat().st_size==f[sfield],'Fixture size changed');fixture_paths.add(f[field])
  with blob(f['input_sha256']).open('rb') as p:require(p.read(1)==bytes([f['input_first_byte']]),'Fixture first byte changed')
 require(len(fixture_paths)==108,'Original fixture path scope changed')
 for reference in frozen['references'].values():
  require(reference['version']=='1.6.0' and reference['asm_enabled'],'Wrong reference')
  for d in reference['file_sha256'].values():blob(d)

 # Use the frozen per-window/child implementation, never collect()/interval().
 sys.path.insert(0,str(root/'pilot'));sys.path.insert(0,str(root/'pilot/helpers'))
 import evidence as report_evidence
 report_evidence.Path=OfflinePath
 import pilot as frozen_pilot
 require(plan['scope']==frozen_pilot.SCOPE,'Frozen sampler code/scope mismatch')
 for name,d in plan['scripts'].items():require(sha(root/'pilot'/name)==d,'Frozen pilot script changed')
 tasks={frozen_pilot.task_id(t):t for t in frozen['tasks']};public_count=0
 for role,source in plan['public_sources'].items():
  group='medium' if role=='medium' else 'private';directory=root/'public-bundles'/group;source_role=source['role']
  prior_plan,prior,terminal=[read(directory/n) for n in ('plan.json','public.json','public-terminal.json')]
  require(terminal['returncode']==0 and terminal['plan_sha256']==sha(directory/'plan.json'),'Original public terminal changed')
  require(terminal['public_receipt_sha256']==sha(directory/'public.json'),'Original public receipt changed')
  for suffix in ('stdout','stderr'):require(terminal[suffix+'_sha256']==sha(directory/('public.'+suffix)),'Public stdio changed')
  require(prior['probes'][source_role]==prior_plan['probes'][source_role]==plan['probes'][role],'Public role image changed')
  public_files={p.name for p in (directory/'public'/source_role).iterdir()};require(public_files=={label+'.json' for label in tasks},'Public tasks changed')
  config=frozen_pilot.configuration(frozen,0,rounds=2,warmup=0)
  for label,t in tasks.items():
   p=directory/'public'/source_role/(label+'.json');relative=str(p.relative_to(directory))
   require(prior['reports'][relative]==sha(p),'Original public raw hash changed')
   image=plan['probes'][role]
   frozen_pilot.verified_child(p,image['path'],image['sha256'],t|dict(iterations=1),config,frozen,True);public_count+=1
 require(public_count==432,'Three-role public replay incomplete')
 complete=[];partial=[];raw_count=0
 for directory in sorted(p for p in (root/'pilot/timing').rglob('*') if p.is_dir() and len(p.relative_to(root/'pilot/timing').parts)==4):
  label,phase,epoch,cpu=directory.relative_to(root/'pilot/timing').parts
  require(label in frozen_pilot.CASES and phase=='0' and epoch=='0' and int(cpu) in frozen_pilot.CPUS,'Executed coordinates changed')
  expected={f'{r}-{d}.json' for r in frozen_pilot.ROLES for d in range(3)};actual={p.name for p in directory.iterdir()}
  require(actual<=expected|{'window.json'},'Unexpected timing files')
  for filename in sorted(actual-{'window.json'}):
   role=filename.rsplit('-',1)[0];image=plan['probes'][role];t=tasks[label]
   frozen_pilot.verified_child(directory/filename,image['path'],image['sha256'],t,frozen_pilot.configuration(frozen,int(cpu)),frozen,True);raw_count+=1
  if 'window.json' in actual:
   require(actual==expected|{'window.json'},'Completed window lost children')
   value,_=frozen_pilot.window(directory,plan,frozen,tasks[label],int(cpu),int(phase),True)
   complete.append((str(directory.relative_to(root/'pilot/timing')),value['qualifies']))
  else:partial.append((str(directory.relative_to(root/'pilot/timing')),len(actual),sorted(expected-actual)))
 require(len(complete)==9 and raw_count==89 and sum(ok for _,ok in complete)==2,'Captured window/count eligibility changed')
 require(partial==[('zstd_mozilla_1048576_3_prepared/0/0/2',8,['registers-2.json'])],'Partial window changed')
 require(not (root/'pilot/result.json').exists(),'Unexpected aggregate result')
 terminal=read(root/'pilot/timing-terminal.json');require(terminal['returncode']==1 and terminal['waited_terminal'] and terminal['recovery_ok'],'True timing exit1 changed')
 for suffix in ('stdout','stderr'):require(terminal[suffix+'_sha256']==sha(root/'pilot'/('timing.'+suffix)),'True timing stdio changed')
 require((root/'pilot/timing.exit').read_text().strip()=='1','Timing exit marker changed')
 owner=import_file('offline_pilot_owner',root/'verifiers/verify_owner.py').verify_owner(root)
 require(owner['verified'] and owner['original_fullgate_terminal'] is None,'Owner recovery failed or gate terminal inferred')
 for run in ('v1','v2'):require(read(root/'runs'/run/'source-probe-before.json')==read(root/'runs'/run/'source-probe-after.json')==plan['input_snapshot'],'Complete source/probe before-after changed')
 return dict(verified=True,actual_pilot_returncode=1,finite_scope_complete=False,complete_attempt_windows=9,raw_child_receipts=89,
             partial_child_receipts=8,qualified_attempt_windows=2,complete_double_physical_core_rows=0,public_reports_replayed=432,
             source_file_counts=source_counts,original_fixture_paths=108,blob_count=len(blobs),local_blobs=len(list((root/'blobs').iterdir())),
             dependency_shared_blobs=len(shared),source_head_continuity=evidence['source_head_continuity'],owner_recovery=True,
             aggregate_ci_computed=False,aggregate_target_gm_computed=False,performance_claims=False,adopted=False,
             eligibility_changed=False,resampling=False,native_processes_launched=0,original_fullgate_terminal=None,
             dependency_canonical_sha256=CANONICAL_MEDIUM)


def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--package',type=Path,default=Path(__file__).resolve().parent)
 p.add_argument('--dependency',type=Path);p.add_argument('--scratch',type=Path);args=p.parse_args()
 package=args.package.resolve();metadata=read(package/'pilot-archive.json')
 require(metadata['dependency']['archive_sha256']==CANONICAL_MEDIUM,'Wrong canonical dependency')
 dep=args.dependency.resolve() if args.dependency else package.parent/metadata['dependency']['package_name']
 require(sha(dep/'archive.json')==metadata['dependency']['manifest_sha256'],'Dependency manifest changed')
 with tempfile.TemporaryDirectory(prefix='vort-pilot-offline-',dir=args.scratch) as temporary:
  scratch=Path(temporary);root=scratch/'pilot';root.mkdir()
  # The dependency is verified first, before using any shared content bytes.
  dependency_module=import_file('offline_medium_dependency',package/'pilot-dependency.py')
  dependency=dependency_module.load_dependency(dep,scratch/'dependency',set(metadata['dependency']['provided_blobs']),metadata['dependency']['provided_blobs'])
  unpack_pilot(package,root,metadata)
  allowed=(str(package),str(scratch),str(dep))
  def audit(event,args):
   if event in ('subprocess.Popen','os.system','os.kill','signal.pidfd_send_signal'):raise RuntimeError('Offline verifier forbids execution/signals')
   if event=='open' and args and isinstance(args[0],(str,bytes)):
    path=os.fsdecode(args[0])
    if path.startswith(('/home/passchaos/project-z/','/tmp/vort-medium-adoption-20261216/','/tmp/vort-zstd-huf-window-registers-20261216/')) and not path.startswith(allowed):
     raise RuntimeError('Offline verifier forbids live capture reads: '+path)
  sys.addaudithook(audit)
  result=verify_payload(root,metadata,dependency)
  print(json.dumps(result,sort_keys=True),flush=True)
 return 0

if __name__=='__main__':raise SystemExit(main())
