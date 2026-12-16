"""Fresh-directory dual-package Dense replay; never executes native code or reads live inputs."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path,PurePosixPath
import shutil
import sys
import tarfile
import tempfile

CANONICAL='c61cd6d8907e34e9625bd7d559e35fbe687472ec23e3e1bd27603f318341e386'
def require(ok,text):
 if not ok:raise ValueError(text)
def read(p):return json.loads(Path(p).read_bytes())
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def safe(name):
 p=PurePosixPath(name);require(not p.is_absolute() and '..' not in p.parts and str(p)==name,'Unsafe member '+name)
 return p
def module(name,path):
 s=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(s);sys.modules[name]=m;s.loader.exec_module(m);return m

def unpack(package,root,metadata):
 whole=root.parent/'dense-delta.tar.xz'
 with whole.open('xb') as out:
  for item in metadata['distribution']['parts']:
   safe(item['name']);p=package/item['name']
   require(p.is_file() and not p.is_symlink() and p.stat().st_size==item['bytes']<=67108864 and sha(p)==item['sha256'],'Dense part mismatch')
   with p.open('rb') as f:shutil.copyfileobj(f,out,1<<20)
 require(whole.stat().st_size==metadata['archive']['bytes'] and sha(whole)==metadata['archive']['sha256'],'Dense whole mismatch')
 observed={}
 with tarfile.open(whole,'r:xz') as bundle:
  for item in bundle:
   safe(item.name);require(item.isfile() and item.name not in observed and item.size<=512<<20,'Invalid Dense member')
   p=root/item.name;p.parent.mkdir(parents=True,exist_ok=True)
   with bundle.extractfile(item) as f,p.open('xb') as out:shutil.copyfileobj(f,out,1<<20)
   observed[item.name]=dict(bytes=item.size,sha256=sha(p))
 index=read(root/'artifact-index.json')
 require(set(observed)==set(index)|{'artifact-index.json'} and len(index)==metadata['files'],'Dense member/index count')
 for name,item in index.items():require(observed[name]==item,'Dense member hash '+name)
 return read(root/'manifest.json')

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--package',type=Path,default=Path(__file__).resolve().parent)
 p.add_argument('--dependency',type=Path);p.add_argument('--scratch',type=Path);a=p.parse_args();os.sched_setaffinity(0,{0})
 package=a.package.resolve();metadata=read(package/'archive.json')
 require(metadata['schema']=='vort.dense-prepared-delta-archive.v1' and not metadata['adopted'] and not metadata['performance_pass']
         and not metadata['official_result_present'] and not metadata['aggregate_target_gm_computed'] and not metadata['aggregate_ci_computed'],'Dense partial claims changed')
 dep=a.dependency.resolve() if a.dependency else package.parent/metadata['dependency']['package_name']
 require(metadata['dependency']['archive_sha256']==CANONICAL and sha(dep/'archive.json')==metadata['dependency']['manifest_sha256'],'Canonical dependency pin mismatch')
 with tempfile.TemporaryDirectory(prefix='vort-dense-dual-offline-',dir=a.scratch) as temporary:
  scratch=Path(temporary);root=scratch/'dense';root.mkdir()
  provider=module('dense_medium_provider',package/'pilot-dependency.py')
  requested=set(metadata['dependency']['provided_blobs'])
  dependency=provider.load_dependency(dep,scratch/'medium',requested,metadata['dependency']['provided_blobs'])
  manifest=unpack(package,root,metadata);shared=dependency['shared']
  require(manifest['dependency_shared_blobs']==metadata['dependency']['provided_blobs'],'Shared blob declaration mismatch')
  def blob(digest):
   path=root/'blobs'/digest
   if not path.exists():
    require(digest in shared,'Missing shared/local blob '+digest);path=Path(shared[digest]['path'])
   descriptor=manifest['blobs'][digest]
   require(path.stat().st_size==descriptor['bytes'] and sha(path)==digest,'Blob hash mismatch')
   return path
  for digest in manifest['blobs']:blob(digest)
  for name,item in manifest['files'].items():
   safe(name);path=root/name;path.parent.mkdir(parents=True,exist_ok=True)
   require(not path.exists(),'Logical member collision')
   with blob(item['blob']).open('rb') as f,path.open('xb') as out:shutil.copyfileobj(f,out,1<<20)
   require(path.stat().st_size==item['bytes'] and sha(path)==item['sha256'],'Logical member mismatch')
  allowed=(str(package),str(dep),str(scratch))
  def audit(event,args):
   if event in ('subprocess.Popen','os.system','os.kill','signal.pidfd_send_signal'):raise RuntimeError('Offline Dense verifier forbids execution/signals')
   if event=='open' and args and isinstance(args[0],(str,bytes)):
    path=os.fsdecode(args[0])
    if path.startswith(('/home/passchaos/project-z/','/tmp/vort-')) and not path.startswith(allowed):raise RuntimeError('Offline Dense verifier forbids live reads: '+path)
  sys.addaudithook(audit)
  verifier=module('offline_dense_payload_verifier',package/'verify-dense.py')
  result=verifier.verify_payload(root,manifest,shared)
  result['dependency_verification']=dependency['verification'];result['dependency_manifest_sha256']=metadata['dependency']['manifest_sha256']
  result['delta_archive_sha256']=metadata['archive']['sha256'];result['delta_indexed_members']=metadata['files']
  result['logical_files']=metadata['logical_files'];result['dependency_shared_blobs']=metadata['shared_blob_count'];result['local_blobs']=metadata['local_blob_count']
  print(json.dumps(result,sort_keys=True),flush=True)
 return 0

if __name__=='__main__':raise SystemExit(main())
