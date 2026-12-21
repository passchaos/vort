"""Reconstruct the mixed decoder's exact source and replay all archived observations."""
from pathlib import Path
import gzip
import hashlib
import json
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
    subprocess.run(['git','apply','--binary','-p2','-'],cwd=root,input=diff,check=True)
    with (root/'source.tar.gz').open('wb') as out:
        subprocess.run(['gzip','-n','-1','-c','source.tar'],cwd=root,stdout=out,check=True)
    (root/'source.tar').unlink()
verify(pkg)
scripts={'current-source':['verify.py'],'cross':['verify.py'],'contracts':['verify.py'],
         'previous-dense-clock':['analyze.py','qualify.py','evaluate-extra.py','controls.py','report.py'],
         'release-clock':['analyze.py','qualify.py','evaluate-extra.py','compare-nine.py','decision.py','report.py']}
with tempfile.TemporaryDirectory() as tmp:
    for label,commands in scripts.items():
        root=Path(tmp)/label;root.mkdir()
        unpack(pkg/(label+'.tar.xz'),root)
        if label=='contracts':
            previous=Path(tmp)/'zstd-small-mixed-integrated-contract-20261222'
            previous.mkdir()
            unpack(pkg.parent/'decode-small-mixed-20261222/contracts.tar.xz',previous)
            verify(previous)
        if label=='cross':cross_source(root)
        if (root/'SHA256SUMS').exists():verify(root)
        for script in commands:
            subprocess.run(['python3','-B',script],cwd=root,check=True)
        if (root/'SHA256SUMS').exists():verify(root)
        if label=='current-source':
            ident=json.loads((root/'identity.json').read_text())
            assert ident['sources']['candidate']['tree']=='7c31cc38b6cd6c563d5728319a25c14ac1c3de96'
            for name in ['candidate.so','base.so','confirm/triplet']:
                assert hashlib.sha256((root/'binaries'/name).read_bytes()).hexdigest()==ident['binary_sha256'][name]
        print('Verified',label,flush=True)
