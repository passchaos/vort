"""Reconstruct a byte-identical original ring-only evidence directory."""
import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import struct
import subprocess
import tarfile
import tempfile
import zlib

HERE=Path(__file__).resolve().parent
OBJ=HERE/"objects"

def digest(b):return hashlib.sha256(b).hexdigest()
def read(p):return json.loads(p.read_bytes())

def local(name):
    if not name or PurePosixPath(name).is_absolute() or ".." in PurePosixPath(name).parts:
        raise ValueError(f"unsafe archive name {name!r}")
    return Path(name)

def read_tar(path):
    out={}
    with tarfile.open(path,"r:xz") as t:
        for m in t:
            local(m.name)
            if not m.isfile() or m.name in out:raise ValueError(m.name)
            out[m.name]=t.extractfile(m).read()
    return out

def store(root,files):
    for name,b in files.items():
        p=root/local(name);p.parent.mkdir(exist_ok=True,parents=True);p.write_bytes(b)

def restore_delta(base,delta):
    return subprocess.check_output(["zstd","-qd","--long=26","--patch-from="+str(base),"-c",str(delta)])

def restore_inputs(out,stage):
    storage=read(HERE/"wire-storage.json")
    store(stage,read_tar(OBJ/"wires.tar.xz"))
    members={}
    for f in ("dickens","ooffice"):
        n=f+"-full.zst";p=stage/n
        members["wire/"+n]=p.read_bytes()
        members["raw/"+f]=subprocess.check_output(["zstd","-qd","-c",str(p)])
    for n,record in storage["deltas"].items():
        members["wire/"+n]=restore_delta(stage/record["against"],stage/record["delta"])
    assert {k:digest(b) for k,b in members.items()}==storage["original_members"]
    target=out/"inputs.tar.xz"
    with tarfile.open(target,"w:xz",preset=3) as t:
        for k,b in sorted(members.items()):
            m=tarfile.TarInfo(k);m.mtime=0;m.mode=0o644;m.size=len(b)
            t.addfile(m,io.BytesIO(b))
    assert digest(target.read_bytes())==storage["original_archive"]

def restore_cross(out,stage):
    spec=read(HERE/"cross-storage.json")
    store(stage,read_tar(OBJ/"cross-images.tar.xz"))
    for target in ("x86-linux-musl","aarch64-linux-musl","wasm32-wasi"):
        for role in ("base","candidate","diag"):
            n=role+"-"+target;r=spec[n];p=stage/n
            if role!="base":p.write_bytes(restore_delta(stage/r["against"],stage/r["delta"]))
            b=p.read_bytes();assert digest(b)==r["sha256"]
            comp=zlib.compressobj(5,zlib.DEFLATED,-zlib.MAX_WBITS)
            g=bytes.fromhex(r["gzip_header"])+comp.compress(b)+comp.flush()+struct.pack("<II",zlib.crc32(b),len(b))
            assert digest(g)==r["original_gzip"]
            store(out,{"images/"+n+".gz":g})

def manifest(root,path):
    count=0
    for line in path.read_text().splitlines():
        h,n=line.split("  ",1)
        if digest((root/local(n)).read_bytes())!=h:raise ValueError(f"hash mismatch: {n}")
        count+=1
    return count

def restore(group,output,temp=None):
    output.mkdir(exist_ok=True,parents=True)
    if any(output.iterdir()):raise ValueError(f"output must be empty: {output}")
    store(output,read_tar(OBJ/(group+"-records.tar.xz")))
    with tempfile.TemporaryDirectory(dir=temp) as root:
        stage=Path(root)
        if group=="push":
            (output/"candidate.patch").write_bytes(gzip.decompress((HERE/"candidate.patch.gz").read_bytes()))
            shutil.copyfile(OBJ/"push-images.tar.xz",output/"executed-images.tar.xz")
            shutil.copyfile(OBJ/"push-memory-images.tar.xz",output/"memory/executed-images.tar.xz")
            restore_inputs(output,stage)
        if group=="contract":shutil.copyfile(OBJ/"contract-images.tar.xz",output/"images.tar.xz")
        if group=="cross":restore_cross(output,stage)
    n=manifest(output,output/"SHA256SUMS")
    if group=="push":n+=manifest(output,output/"supplement/SHA256SUMS")
    return n

if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("--group",required=True,choices=["push","contract","cross"]);p.add_argument("--output",required=True,type=Path)
    p.add_argument("--scratch",type=Path,default=None,help="parent directory for temporary binary restoration")
    a=p.parse_args();n=restore(a.group,a.output,a.scratch);print(a.group,n,"original manifest entries verified")
