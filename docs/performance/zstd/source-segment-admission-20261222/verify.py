"""Recover the original byte-identical evidence folders and replay physical selection."""
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tarfile
import tempfile
import zlib

root=Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as temp:
    work=Path(temp)
    with tarfile.open(root/"observations.tar.xz") as archive:
        for member in archive:
            target=work/member.name
            assert member.isfile() and target.resolve().is_relative_to(work) and not target.exists()
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(archive.extractfile(member).read())
    meta=json.loads((work/"gzip-headers.json").read_bytes())
    for name,params in meta.items():
        case=work/name
        plain=(case/"frozen.tar").read_bytes()
        compressor=zlib.compressobj(params["level"],zlib.DEFLATED,-15)
        body=compressor.compress(plain)+compressor.flush()
        gz=bytes.fromhex(params["header"])+body+struct.pack("<II",zlib.crc32(plain),len(plain))
        assert hashlib.sha256(gz).hexdigest()==params["sha256"]
        (case/"frozen.tar.gz").write_bytes(gz)
        subprocess.run(["sha256sum","--quiet","-c","SHA256SUMS"],cwd=case,check=True)
        if name=="dense":
            subprocess.run([sys.executable,"-B","verify.py"],cwd=case,check=True)
            row=case/"per-row.csv"
        else:
            env=dict(os.environ,VORT_DECODE_TOOLS=str(case/"offline"))
            for args in (["analyze.py","makeup"],["clean-pairs.py"],["verify-archive.py"]):
                subprocess.run([sys.executable,"-B",*args],cwd=case,env=env,check=True)
            row=case/"makeup/per-row.csv"
        assert row.read_bytes().replace(b"\r\n", b"\n")== (root/(name+"-rows.csv")).read_bytes()
        subprocess.run(["sha256sum","--quiet","-c","SHA256SUMS"],cwd=case,check=True)
