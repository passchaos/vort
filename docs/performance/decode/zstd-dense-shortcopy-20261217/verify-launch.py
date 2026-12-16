"""External recorder for the actual standalone dual-package offline verifier exit."""
import hashlib,json,os
from pathlib import Path
import subprocess,sys
ROOT=Path(__file__).resolve().parent
def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def main():
 os.sched_setaffinity(0,{0});argv=[sys.executable,'-B',str(ROOT/'verify.py'),'--package',str(ROOT),'--scratch','/tmp']
 marker=ROOT/'verify.exit';marker.unlink(missing_ok=True);terminal=ROOT/'verify-terminal.json';terminal.unlink(missing_ok=True)
 print(json.dumps(dict(event='offline-dual-launch',argv=argv)),flush=True)
 with (ROOT/'verify.stdout').open('wb') as out,(ROOT/'verify.stderr').open('wb') as err:child=subprocess.run(argv,cwd=ROOT,stdout=out,stderr=err)
 data=dict(schema='vort.dense-offline-verifier-terminal.v1',argv=argv,returncode=child.returncode,waited_terminal=True,
  native_processes_launched=0,codec_samples_launched=0,stdout_sha256=sha(ROOT/'verify.stdout'),stderr_sha256=sha(ROOT/'verify.stderr'),verifier_sha256=sha(ROOT/'verify.py'))
 terminal.write_text(json.dumps(data,indent=2,sort_keys=True)+'\n');marker.write_text(str(child.returncode)+'\n')
 print(json.dumps(dict(event='offline-dual-actual-terminal',returncode=child.returncode,terminal=str(terminal))),flush=True)
 return child.returncode if child.returncode>=0 else 128-child.returncode
if __name__=='__main__':raise SystemExit(main())
