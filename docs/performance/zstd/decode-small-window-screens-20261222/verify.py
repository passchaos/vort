"""Validate preserved clocks independently of the current checkout's generated binaries."""
from pathlib import Path
import hashlib,subprocess,tarfile,tempfile
root=Path(__file__).resolve().parent
def verify(d,manifest='SHA256SUMS'):
    for l in (d/manifest).read_text().splitlines():
        h,name=l.split(maxsplit=1)
        f=(d/name.lstrip('*')).resolve()
        if not f.is_relative_to(d) or hashlib.sha256(f.read_bytes()).hexdigest()!=h:raise ValueError(name)
verify(root)
with tempfile.TemporaryDirectory() as tmp:
    for label,commands in [('short-headers',('analyze.py','qualify.py','supplement.py','report.py')),
                           ('tiny-dispatch',('verify-artifacts.py',)),('mixed-clock',('analyze.py',)),
                           ('xray-profile',())]:
        d=Path(tmp)/label;d.mkdir()
        with tarfile.open(root/(label+'.tar.xz')) as t:
            for item in t:
                name=(d/item.name).resolve()
                if not name.is_relative_to(d) or not item.isfile():raise ValueError(item.name)
                name.parent.mkdir(exist_ok=True,parents=True)
                with name.open('xb') as f:f.write(t.extractfile(item).read())
        verify(d)
        for script in commands:subprocess.run(['python3','-B',script],cwd=d,check=True)
        verify(d)
        print('Verified',label,flush=True)
