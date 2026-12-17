"""Capture only the independent offline artifact verifier's true terminal."""
import hashlib,json,os,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parent;os.sched_setaffinity(0,{0})
argv=['taskset','-c','0',sys.executable,'-B',str(ROOT/'verify.py')]
paths=[ROOT/n for n in ('verify.py','archive.json','raw.tar.xz','SHA256SUMS')]
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
before={p.name:sha(p) for p in paths}
with (ROOT/'verify.stdout').open('xb') as out,(ROOT/'verify.stderr').open('xb') as err:
 child=subprocess.Popen(argv,cwd=ROOT,stdout=out,stderr=err);print(json.dumps(dict(pid=child.pid,argv=argv)),flush=True);code=child.wait()
after={p.name:sha(p) for p in paths}
record=dict(argv=argv,returncode=code,waited_terminal=True,inputs_before=before,inputs_after=after,inputs_equal=before==after,stdout_sha256=sha(ROOT/'verify.stdout'),stderr_sha256=sha(ROOT/'verify.stderr'),original_fullgate_returncode=1,artifact_verification_only=True,native_execution=False,new_gate_execution=False)
(ROOT/'verify-terminal.json').write_text(json.dumps(record,sort_keys=True,indent=2)+'\n');(ROOT/'verify.exit').write_text(str(code)+'\n')
if code==0:(ROOT/'verification.json').write_text(json.dumps(json.loads((ROOT/'verify.stdout').read_text()),sort_keys=True,indent=2)+'\n')
print(json.dumps(record,indent=2));assert before==after;raise SystemExit(code)
