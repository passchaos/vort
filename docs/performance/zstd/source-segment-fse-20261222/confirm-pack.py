"""Freeze only the completed long-batch experiment associated with the first 80 conditions."""
from pathlib import Path
import csv
import hashlib
import json
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
sha=lambda b:hashlib.sha256(b).hexdigest()
read=lambda p:json.loads(p.read_bytes())
parent=HERE.parent/'zstd-stream-fse-confirm-20261222'
phase=parent/'primary'
receipt=read(phase/'completed-phases.json')
for name,key in [('per-row.csv','per_row_sha256'),('summary.json','summary_sha256')]:
    assert sha((phase/name).read_bytes())==receipt[key]
subprocess.run([sys.executable,'-B',str(phase/'analyze.py'),*receipt['phases']],cwd=phase,check=True)
(HERE/'.work').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=HERE/'.work',prefix='confirm-') as temporary:
    t=Path(temporary)
    dst=t/'primary'
    shutil.copytree(phase,dst)
    shutil.copyfile(parent/'register.py',t/'register.py')
    with (t/'MANIFEST.sha256').open('w') as f:
        for p in sorted(t.rglob('*')):
            if p.is_file() and p.name!='MANIFEST.sha256':print(sha(p.read_bytes()),p.relative_to(t),sep='  ',file=f)
    subprocess.run(['tar','--sort=name','--mtime=@0','--owner=0','--group=0','--numeric-owner','-cf',str(t/'archive.tar'),'-C',str(t),'MANIFEST.sha256','register.py','primary'],check=True)
    archive=HERE/'confirmation.tar.zst'
    subprocess.run(['zstd','-q','-f','--single-thread','-10',str(t/'archive.tar'),'-o',str(archive)],check=True)
    archive.chmod(0o644)
shutil.copyfile(phase/'per-row.csv',HERE/'confirmation-rows.csv')
print('confirmation',read(phase/'summary.json')['counts'])
