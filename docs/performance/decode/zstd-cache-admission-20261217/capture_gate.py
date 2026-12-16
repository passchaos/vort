"""Copy existing completed parent gate files, without running or probing a build."""
import hashlib,json,os
from pathlib import Path
ROOT=Path(__file__).resolve().parent
EXP=Path('/home/passchaos/project-z/vort-zstd-cache-admission-20261217/experiment')
os.sched_setaffinity(0,{0})
terminal=EXP/'fullgate/terminal.json'
assert terminal.is_file(),'Parent gate has no true terminal; do not capture incomplete files'
t=json.loads(terminal.read_bytes());assert t['waited_terminal'] and t['source_digest']=='7f298cc686e10053bfefbf168c7de98f87600687188aec459c52cba1a0ffd0f6'
files={}
for name in ('terminal.json','argv.json','source-before.json','source-after.json','stdout','stderr','exit'):
 data=(EXP/'fullgate'/name).read_bytes();target='fullgate-'+name;(ROOT/target).write_bytes(data);files[target]=dict(bytes=len(data),sha256=hashlib.sha256(data).hexdigest())
data=(EXP/'full_gate.py').read_bytes();(ROOT/'fullgate-recorder.py').write_bytes(data);files['fullgate-recorder.py']=dict(bytes=len(data),sha256=hashlib.sha256(data).hexdigest())
(ROOT/'fullgate-manifest.json').write_text(json.dumps(dict(schema='vort.admission-fullgate-supplement.v1',files=files,existing_parent_terminal_only=True,no_native_execution=True,actual_returncode=t['exit_code']),sort_keys=True,indent=2)+'\n')
print(json.dumps(dict(actual_returncode=t['exit_code'],copied_files=len(files),source_digest=t['source_digest']),sort_keys=True))
