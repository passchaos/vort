"""Reconstruct the mixed decoder's exact source and replay all archived observations."""
from pathlib import Path
import gzip
import hashlib
import json
import os
import subprocess
import tarfile
import tempfile

pkg=Path(__file__).resolve().parent
def verify(root):
    for line in (root/'SHA256SUMS').read_text().splitlines():
        expected,name=line.split(maxsplit=1)
        path=(root/name.lstrip('*')).resolve()
        if not path.is_relative_to(root) or hashlib.sha256(path.read_bytes()).hexdigest()!=expected:
            raise ValueError(name)
def unpack(archive_path,root):
    with tarfile.open(archive_path) as archive:
        for entry in archive:
            file=(root/entry.name).resolve()
            if not file.is_relative_to(root) or not entry.isfile():raise ValueError(entry.name)
            file.parent.mkdir(parents=True,exist_ok=True)
            with file.open('xb') as f:f.write(archive.extractfile(entry).read())

def cross_source(root):
    previous=pkg.parent/'decode-terminal-staging-20261222/cross.tar.xz'
    with tarfile.open(previous) as archive:
        (root/'source.tar').write_bytes(gzip.decompress(archive.extractfile('source.tar.gz').read()))
    diff=gzip.decompress((pkg/'cross-source.delta.gz').read_bytes())
    # Treat the extracted tar as a standalone patch target when TMPDIR is inside a checkout.
    env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(root.parent))
    subprocess.run(['git','apply','--binary','-p2','-'],cwd=root,env=env,input=diff,check=True)
    with (root/'source.tar.gz').open('wb') as out:
        subprocess.run(['gzip','-n','-1','-c','source.tar'],cwd=root,stdout=out,check=True)
    (root/'source.tar').unlink()
verify(pkg)
scripts={'current-source':['verify.py'],'cross':['verify.py'],'contracts':['verify.py'],
         'source-sink':['verify.py'],'caller-buffer':['verify.py'],'header-screen':['verify.py'],'tail-screen':['verify.py'],
         'release-clock':['analyze.py','qualify.py','evaluate-extra.py','decision.py','derive.py','report.py']}
with tempfile.TemporaryDirectory() as tmp:
    for label,commands in scripts.items():
        root=Path(tmp)/label;root.mkdir()
        unpack(pkg/(label+'.tar.xz'),root)
        if label=='contracts':
            for name, package in [('zstd-small-layout-contract-20261222','decode-dense-output-20261222'),('zstd-small-mixed-integrated-contract-20261222','decode-small-mixed-20261222')]:
                previous=Path(tmp)/name
                previous.mkdir()
                unpack(pkg.parent/package/'contracts.tar.xz',previous)
                verify(previous)
        if label=='cross':cross_source(root)
        if (root/'SHA256SUMS').exists():verify(root)
        for script in commands:
            subprocess.run(['python3','-B',script],cwd=root,check=True)
        if (root/'SHA256SUMS').exists():verify(root)
        if label=='current-source':
            ident=json.loads((root/'identity.json').read_text())
            assert ident['sources']['candidate']['tree']=='efc64c92d4f2119e4103783d78bb13cd732f41f3'
            for name in ['candidate.so','base.so','confirm/triplet']:
                assert hashlib.sha256((root/'binaries'/name).read_bytes()).hexdigest()==ident['binary_sha256'][name]
        print('Verified',label,flush=True)
