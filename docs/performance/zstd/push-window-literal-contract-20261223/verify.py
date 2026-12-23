"""Verify package and source manifests, replay logical contracts and optionally the saved binaries."""
import argparse
import contextlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from materialize import HERE,package_hashes,reconstruct,sibling_view
from results import summarize
import records

def verify(out,siblings,args):
    n,size=reconstruct(out,siblings)
    cmd=[sys.executable,'-B',out/'tail_verify.py']
    if args.replay:
        cmd.append('--replay-transitions')
    subprocess.run(cmd,cwd=out,check=True)
    if args.replay_cross:
        subprocess.run([sys.executable,'-B',out/'tail-cross/verify.py','--replay'],cwd=out/'tail-cross',check=True)
    recheck=summarize(out)
    records.require(json.loads((HERE/'summary.json').read_bytes())==recheck,'published summary differs')
    records.require((HERE/'stages.csv').read_bytes()==(out/'tail-resources/stages.csv').read_bytes(),'published stage table differs')
    print(f'Verified {n} original files, {size} bytes, 234 public pairs, 58 transition pairs, 3 target ISAs and the 256 KiB stack control.')
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--siblings',type=Path,help='Published sibling packages (normally the parent of this directory)')
    p.add_argument('--restore',type=Path,help='Retain the complete original layout in an empty directory')
    p.add_argument('--scratch',type=Path,help='Temporary directory for the default reconstruction')
    p.add_argument('--replay',action='store_true',help='Also run both saved native transition diagnostic libraries')
    p.add_argument('--replay-cross',action='store_true',help='Also run the archived cross-target programs using their original runner requirements')
    opt=p.parse_args()
    package_hashes()
    with sibling_view(opt.siblings,opt.scratch) as siblings,contextlib.ExitStack() as temporary:
        if opt.restore is None:
            folder=temporary.enter_context(tempfile.TemporaryDirectory(prefix='vort-literal-contract-',dir=opt.scratch))
            out=Path(folder)
        else:out=opt.restore.resolve()
        verify(out,siblings,opt)
if __name__=='__main__':
    main()
