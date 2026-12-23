"""Verify and optionally extract the complete frozen fused-sequence physical clock."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
def safe(name):
    if not name or PurePosixPath(name).is_absolute() or any(p in ('','.','..') for p in name.split('/')):
        raise ValueError(name)
    return Path(name)
def check_manifest(root, name='SHA256SUMS'):
    found=set()
    for line in (root/name).read_text().splitlines():
        h,n=line.split('  ',1)
        if n in found or sha(root/safe(n))!=h:
            raise ValueError(n)
        found.add(n)
    return found
def unpack(root):
    assert root.is_dir() and not any(root.iterdir())
    read={}
    proc=subprocess.Popen(['zstd','-qd','-c',str(HERE/'observations.tar.zst')],stdout=subprocess.PIPE)
    with proc.stdout,tarfile.open(fileobj=proc.stdout,mode='r|') as archive:
        for m in archive:
            assert m.isfile() and m.name not in read
            b=archive.extractfile(m).read()
            out=root/safe(m.name);out.parent.mkdir(parents=True,exist_ok=True);out.write_bytes(b)
            read[m.name]=True
    assert proc.wait()==0
    meta=json.loads((HERE/'bundle.json').read_bytes())
    for n,stored in meta['public_files'].items():
        path=root/safe(n);assert not path.exists();path.parent.mkdir(parents=True,exist_ok=True)
        if stored == "README.md":
            with tarfile.open(HERE / "publication-originals.tar.xz", "r:xz") as originals:
                path.write_bytes(originals.extractfile("README.md").read())
        elif stored == "candidate.patch":
            path.write_bytes(gzip.decompress((HERE / "candidate.patch.gz").read_bytes()))
        else:
            path.write_bytes((HERE/safe(stored)).read_bytes())
    assert sha(root/'SHA256SUMS')==meta['original_manifest_sha256']
    expected=check_manifest(root)
    assert len(expected)==meta['original_manifest_entries']
    actual={p.relative_to(root).as_posix() for p in root.rglob('*') if p.is_file()}
    assert actual==expected|{'SHA256SUMS'}
    return meta
def siblings(path):
    for p in [path] if path else [HERE.parent, HERE.parents[1]/'zstd', HERE.parents[2]/'zstd']:
        if (p/'block-local-checksum-clock-20261223/SHA256SUMS').is_file():return p.resolve()
    raise ValueError('Supply --siblings with the directory containing the published Zstd studies.')
def verify(root,args):
    meta=unpack(root)
    subprocess.run([sys.executable,'-B',str(root/'analyze.py')],cwd=root,check=True)
    sub='import native_replay; source=native_replay.check_trees()[1]; print(source["candidate_src_tree"])'
    assert subprocess.check_output([sys.executable,'-B','-c',sub],cwd=root,text=True).strip()==meta['candidate_src_tree']
    native=0
    if args.replay:
        cmd=[sys.executable,'-B',str(root/'native_replay.py'),'--siblings',str(siblings(args.siblings))]
        if args.scratch:cmd+=['--scratch',str(args.scratch.resolve())]
        actual=json.loads(subprocess.check_output(cmd,cwd=root))
        assert actual==json.loads((root/'native-replay.json').read_bytes())
        native=actual['ordinary_guarded_runs']
    print(json.dumps(dict(raw_files_verified=meta['original_manifest_entries'],physical_decision=meta['decision'],
                          acquired_frames=meta['acquired_frames'],native_guarded_conditions=native),sort_keys=True))
if __name__=='__main__':
    assert __debug__,'Verification requires enabled Python assertions.'
    p=argparse.ArgumentParser()
    p.add_argument('--extract-to',type=Path);p.add_argument('--scratch',type=Path);p.add_argument('--siblings',type=Path)
    p.add_argument('--replay',action='store_true')
    args=p.parse_args();check_manifest(HERE)
    if args.extract_to:
        out=args.extract_to.resolve();out.mkdir(parents=True,exist_ok=True);verify(out,args)
    else:
        with tempfile.TemporaryDirectory(dir=args.scratch) as d:verify(Path(d),args)
