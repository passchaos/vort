"""Reconstruct the cycle shares from original IP and LBR traces and verify both screens."""
from pathlib import Path
import hashlib
import json
import os
import statistics
import subprocess
import tarfile
import tempfile

pkg=Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as tmp:
    for label in ('profiles','parse-reuse','retained-literals'):
        root=Path(tmp)/label
        root.mkdir()
        with tarfile.open(pkg/(label+'.tar.xz')) as tar:
            for entry in tar:
                file=(root/entry.name).resolve()
                if not file.is_relative_to(root) or not entry.isfile():raise ValueError(entry.name)
                file.parent.mkdir(exist_ok=True,parents=True)
                with file.open('xb') as out:out.write(tar.extractfile(entry).read())
        if label!='profiles':
            for l in (root/'SHA256SUMS').read_text().splitlines():
                digest,fn=l.split(maxsplit=1)
                assert hashlib.sha256((root/fn.lstrip('*')).read_bytes()).hexdigest()==digest
            continue
        expected=(root/'summary.json').read_bytes()
        subprocess.run(['python3','-B','analyze.py'],cwd=root,env=dict(os.environ,VORT_PROFILE_ELF=str(root/'measured-vort.so')),check=True)
        assert (root/'summary.json').read_bytes()==expected
        summary=json.loads(expected)
        plan=json.loads((root/'plan.json').read_text())
        repeat=json.loads((root/'repeat.json').read_text())
        assert len(repeat)==16 and len(summary['observations'])==8
        maximum=0
        for name,row in summary['observations'].items():
            for role in ['vort','ref']:
                data=repeat[name+'-'+role]
                assert len(data)==7 and all(s['running']==s['enabled'] for s in data)
                observed=statistics.median(s['instructions']/plan['batch_calls'] for s in data[1:])
                maximum=max(maximum,abs(observed-row['counter'][role]['instructions']))
        print('Maximum independent instruction difference per call', maximum)
