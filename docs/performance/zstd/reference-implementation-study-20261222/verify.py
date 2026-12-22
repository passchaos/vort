"""Recompute the pinned source study and both experimental candidates from the sealed evidence."""
import argparse
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile


HERE=Path(__file__).resolve().parent
PILOT_SEAL={'primary':'f06abd3b8bed5d0c2247c3403f2ddb3b3db387cd91bf7d100b006ec8b1ff3de1',
            'long-batch':'9acabaebd8e272d6ca2fedebe3e0dad0e84be6ca1f8310947195fed1c4441279'}
SIBLINGS=('source-first-block-fse-20261222','source-segment-fse-20261222',
          'source-segment-prefix-20261222','source-segment-admission-20261222')

def sha(data):
    return hashlib.sha256(data).hexdigest()

def checksums(root):
    for line in (root/'SHA256SUMS').read_text().splitlines():
        digest,name=line.split(maxsplit=1)
        path=root/name
        assert not path.is_symlink() and path.resolve().is_relative_to(root)
        assert sha(path.read_bytes())==digest,name

def siblings(provided):
    choices=[provided] if provided else [HERE.parent,HERE.parent.parent/'zstd']
    for root in choices:
        root=root.resolve()
        if all((root/d/'SHA256SUMS').is_file() for d in SIBLINGS):return root
    raise FileNotFoundError('Use --siblings with the directory containing the four published source decoder evidence packages.')

def python(path,*args):
    subprocess.run([sys.executable,'-B',str(path),*map(str,args)],cwd=path.parent,check=True)

def primary_evidence(tmp,root):
    data=subprocess.check_output(['zstd','-q','-dc',HERE/'x2/pilots.tar.zst'])
    seen=set()
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        for f in tar:
            parts=Path(f.name).parts
            assert f.isfile() and len(parts)==2 and parts[0] in PILOT_SEAL and parts[1] not in ('..','.')
            assert f.name not in seen
            seen.add(f.name)
            p=tmp/f.name;p.parent.mkdir(exist_ok=True)
            p.write_bytes(tar.extractfile(f).read())
    for name,expected in PILOT_SEAL.items():
        d=tmp/name
        assert sha((d/'SHA256SUMS').read_bytes())==expected
        checksums(d)
    early=tmp/'primary';long=tmp/'long-batch'
    replay=tmp/'restored'
    python(long/'package.py','verify',long,'--primary',early,'--dependencies',root,'--replay','--extract-to',replay)
    artifact=replay/'primary'
    assert (artifact/'evidence/candidate.patch.gz').read_bytes()==(HERE/'x2/candidate.patch.gz').read_bytes()
    for sub in (early/'results.json',long/'results.json'):
        assert json.loads(sub.read_bytes())['decision'] in ('inconclusive','independent-descriptive-complete')
    return artifact

def census(root,tmp):
    path=HERE/'census/replay.py'
    spec=importlib.util.spec_from_file_location('resident_x2_census',path)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    work=tmp/'census-wires';work.mkdir()
    mod.replay(root,work)
    return work/'bodies'

def main():
    if not __debug__:raise SystemExit('Python assertions must be enabled.')
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--siblings',type=Path,help='Published docs/performance/zstd directory')
    parser.add_argument('--scratch-parent',type=Path,help='Directory for temporary files. Defaults to TMPDIR, or Linux /dev/shm when space permits.')
    parser.add_argument('--mixed-wires',type=Path,help='Optional directory with all 72 mixed-size frozen wires, materialized under their registered names or SHA-256')
    args=parser.parse_args()
    checksums(HERE)
    root=siblings(args.siblings)
    scratch=args.scratch_parent or os.environ.get('TMPDIR')
    if not scratch and Path('/dev/shm').is_dir() and shutil.disk_usage('/dev/shm').free>512*2**20:
        scratch='/dev/shm'
    with tempfile.TemporaryDirectory(prefix='vort-zstd-study-',dir=scratch) as work:
        tmp=Path(work).resolve()
        os.environ['TMPDIR']=str(tmp)
        artifact=primary_evidence(tmp,root)
        python(HERE/'x2/contracts.py','--images',artifact/'images')
        wires=census(root,tmp)
        python(HERE/'upstream/verify.py','--wire-cohort','ordinary_source','--wire-dir',wires)
        if args.mixed_wires:
            python(HERE/'upstream/verify.py','--wire-cohort','mixed_size','--wire-dir',args.mixed_wires.resolve())
        python(HERE/'early-offset/verify.py','--images',artifact/'images')
    print('Verified the pinned source study, X2 behavioral and timing evidence and early-offset instruction-count evidence.',flush=True)

if __name__=='__main__':
    sys.dont_write_bytecode=True
    main()
