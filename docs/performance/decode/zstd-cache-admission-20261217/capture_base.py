"""Record a preliminary base-only offline parse while the parent gate is live."""
import hashlib,json,os,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parent;os.sched_setaffinity(0,{0})
argv=['taskset','-c','0',sys.executable,'-B',str(ROOT/'verify.py'),'--base-only']
with (ROOT/'base-verify.stdout').open('xb') as out,(ROOT/'base-verify.stderr').open('xb') as err:
 child=subprocess.Popen(argv,cwd=ROOT,stdout=out,stderr=err);print(json.dumps(dict(pid=child.pid,argv=argv)),flush=True);code=child.wait()
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
record=dict(argv=argv,returncode=code,waited_terminal=True,fullgate_examined=False,codec_processes_launched=0,stdout_sha256=sha(ROOT/'base-verify.stdout'),stderr_sha256=sha(ROOT/'base-verify.stderr'))
(ROOT/'base-verify-terminal.json').write_text(json.dumps(record,sort_keys=True,indent=2)+'\n');(ROOT/'base-verify.exit').write_text(str(code)+'\n');print(json.dumps(record,indent=2),flush=True);raise SystemExit(code)
