"""Capture only existing failed-gate records and kernel proof; never execute a gate."""
import hashlib,io,json,os,tarfile
from pathlib import Path
ROOT=Path(__file__).resolve().parent
EXP=Path('/home/passchaos/project-z/vort-zstd-cache-admission-20261217/experiment')
PROOF=Path('/tmp/vort-zstd-fullgate-oom-proof-20261217')
BASE=ROOT.parent/'zstd-cache-admission-20261217'
def ident(b):return dict(bytes=len(b),sha256=hashlib.sha256(b).hexdigest())
def write(p,x):p.write_text(json.dumps(x,sort_keys=True,indent=2)+'\n')
def sums():
 (ROOT/'SHA256SUMS').write_text(''.join(ident(p.read_bytes())['sha256']+'  '+p.name+'\n' for p in sorted(ROOT.iterdir()) if p.is_file() and p.name!='SHA256SUMS'))
def main():
 os.sched_setaffinity(0,{0});members={}
 for n in ('argv.json','source-before.json','source-after.json','stdout','stderr','terminal.json','exit','monitor-summary.json'):members['gate/'+n]=(EXP/'fullgate'/n).read_bytes()
 for n in ('full_gate.py','source_state.py'):members['recorders/'+n]=(EXP/n).read_bytes()
 for n in ('evidence.json','kernel-evidence.txt'):members['kernel/'+n]=(PROOF/n).read_bytes()
 terminal=json.loads(members['gate/terminal.json']);assert terminal['exit_code']==terminal['child_returncode']==1 and terminal['waited_terminal']
 base_meta=json.loads((BASE/'archive.json').read_bytes());base_manifest=json.loads((BASE/'manifest.json').read_bytes());state=json.loads(members['gate/source-before.json'])
 assert base_manifest['source_states']['admission']==state
 link=dict(package_name=BASE.name,base_archive_sha256=base_meta['archive']['sha256'],archive_manifest_sha256=ident((BASE/'archive.json').read_bytes())['sha256'],source_manifest_sha256=ident((BASE/'manifest.json').read_bytes())['sha256'],source_state_sha256=ident(members['gate/source-before.json'])['sha256'],source_digest=state['digest'],source_files=len(state['sha256']),vail_files=len(state['dependency']['sha256']),scope='base historical pending record stays unchanged; this supplement records actual failure')
 members['base-link.json']=(json.dumps(link,sort_keys=True,indent=2)+'\n').encode()
 index={n:ident(b) for n,b in members.items()};members['artifact-index.json']=(json.dumps(index,sort_keys=True,indent=2)+'\n').encode()
 archive=ROOT/'raw.tar.xz'
 with tarfile.open(archive,'w:xz',preset=3) as bundle:
  for n,b in sorted(members.items()):
   m=tarfile.TarInfo(n);m.size,m.mtime,m.mode=len(b),0,0o644;bundle.addfile(m,io.BytesIO(b))
 meta=dict(schema='vort.admission-fullgate-failure-archive.v1',archive=ident(archive.read_bytes()),indexed_members=len(index),tar_members=len(members),base_link=link,source_digest=state['digest'],original_gate_actual_returncode=1,artifact_verification_is_not_gate_success=True,raw_source_bytes_included=False,rf_elf_bytes_included=False,native_execution=False)
 write(ROOT/'archive.json',meta);sums();print(json.dumps(meta,sort_keys=True,indent=2))
if __name__=='__main__':main()
