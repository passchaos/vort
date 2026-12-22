"""Restore exact inputs, original experiment directories and measured shared libraries."""
import argparse
import bz2
import gzip
import hashlib
import io
import json
import os
from pathlib import Path,PurePosixPath
import struct
import subprocess
import tarfile
import tempfile
import zlib

HERE=Path(__file__).resolve().parent
OBJ=HERE/"objects"
def sha(data):return hashlib.sha256(data).hexdigest()
def read(p):return json.loads(p.read_bytes())
def checked(b,h,label):
    if sha(b)!=h:raise ValueError("wrong SHA-256 for "+label)
    return b

def child(name):
    p=PurePosixPath(name)
    if not name or p.is_absolute() or ".." in p.parts:raise ValueError("invalid member path")
    return Path(name)

def contents(p):
    result={}
    with tarfile.open(p,"r:xz") as t:
        for m in t:
            child(m.name)
            if not m.isfile() or m.name in result:raise ValueError(m.name)
            result[m.name]=t.extractfile(m).read()
    return result

def write(out,files):
    for name,b in files.items():
        f=out/child(name);f.parent.mkdir(exist_ok=True,parents=True);f.write_bytes(b)

def ring_location(path=None):
    d=read(HERE/"dependency.json")
    choices=[path] if path else [HERE.parent/d["published_package"],HERE.parents[1]/"zstd"/d["published_package"]]
    for root in choices:
        if root and (root/"wire-storage.json").is_file():return root
    raise FileNotFoundError("pass --ring-package pointing to the published "+d["published_package"])

def dep(ring,key):
    p=ring/child(key);h=read(HERE/"dependency.json")["files"][key]
    checked(p.read_bytes(),h,key);return p

def restore_inputs(out,ring,temp):
    info=read(HERE/"inputs.json");prior=contents(dep(ring,"objects/wires.tar.xz"))
    layout=read(dep(ring,"wire-storage.json"));extra=contents(OBJ/"slice-wires.tar.xz")
    with tempfile.TemporaryDirectory(dir=temp) as tmp:
        w=Path(tmp);write(w,prior)
        for case,r in info.items():
            n=case+".zst"
            if case+".on" in extra:b=extra[case+".on"]
            elif n in prior:b=prior[n]
            else:
                v=layout["deltas"][n]
                b=subprocess.check_output(["zstd","-qd","--long=26","--patch-from="+str(w/child(v["against"])),"-c",str(w/child(v["delta"]))])
            checked(b,r["wire_sha"],case+".on")
            assert b[:4]==bytes.fromhex("28b52ffd") and b[4]&4
            off=b[:4]+bytes([b[4]^4])+b[5:-4];checked(off,r["unchecked_sha"],case+".off")
            raw=subprocess.check_output(["zstd","-qd","-c"],input=b);checked(raw,r["raw_sha"],case+".raw");assert len(raw)==r["size"]
            write(out,{case+".on":b,case+".off":off,case+".raw":raw})
    return len(info)

def signed(data):
    v=int.from_bytes(data,"little");return -(v&((1<<63)-1)) if v>>63 else v

def patch(old,delta,maxlen):
    if len(delta)<32 or delta[:8]!=b"BSDIFF40":raise ValueError("invalid BSDIFF40 header")
    cn,dn,size=[signed(delta[i:i+8]) for i in (8,16,24)]
    if cn<0 or dn<0 or size!=maxlen or 32+cn+dn>len(delta):raise ValueError("invalid delta extents")
    ctrl=bz2.decompress(delta[32:32+cn]);dif=bz2.decompress(delta[32+cn:32+cn+dn]);extra=bz2.decompress(delta[32+cn+dn:])
    oldpos=ci=di=ei=0;new=bytearray()
    if len(ctrl)%24:raise ValueError("partial delta tuple")
    while len(new)<size:
        if ci+24>len(ctrl):raise ValueError("missing delta tuple")
        x,y,z=[signed(ctrl[ci+s:ci+s+8]) for s in (0,8,16)];ci+=24
        if min(x,y)<0 or len(new)+x+y>size or di+x>len(dif) or ei+y>len(extra):raise ValueError("delta tuple exceeds extent")
        chunk=bytearray(dif[di:di+x]);di+=x
        beg=max(0,-oldpos);end=min(x,len(old)-oldpos)
        if end>beg:chunk[beg:end]=bytes((a+b)&255 for a,b in zip(chunk[beg:end],old[oldpos+beg:oldpos+end]))
        new.extend(chunk);new.extend(extra[ei:ei+y]);ei+=y;oldpos+=x+z
    if ci!=len(ctrl) or di!=len(dif) or ei!=len(extra):raise ValueError("unused patch data")
    return bytes(new)

def image_objects(ring):
    spec=read(HERE/"image-storage.json");enc=contents(OBJ/"images.tar.xz")
    prev=contents(dep(ring,"objects/push-images.tar.xz"));con=contents(dep(ring,"objects/contract-images.tar.xz"))
    raw={"prior-push":prev["base.so"],"prior-contract":con["base.so"],"prior-reference":prev["libzstd.so.1.6.0"],"prior-runner":prev["runner.so"]}
    for n,e in spec["nodes"].items():
        if e["method"]=="raw":b=enc[e["member"]]
        elif e["method"]=="same":b=raw[e["against"]]
        elif e["method"]=="bsdiff":b=patch(raw[e["against"]],enc[e["member"]],e["bytes"])
        else:raise ValueError(n)
        assert len(b)==e["bytes"];raw[n]=checked(b,e["sha256"],n)
    return raw,enc

def literal_archive(p,images,members):
    spec=read(HERE/"image-storage.json");expected=spec["literal_members"]
    with tarfile.open(p,"w:xz",preset=4) as t:
        for k,h in sorted(expected.items()):
            b=members["literal/"+k] if k.endswith(".delta") else images["lit-"+k]
            checked(b,h,k);m=tarfile.TarInfo(k);m.size=len(b);m.mode=0o644;m.mtime=0;t.addfile(m,io.BytesIO(b))
    checked(p.read_bytes(),spec["literal_archive_sha"],"images.tar.xz")

def original(group,out):
    s=read(HERE/"originals.json")[group];files={p.relative_to(out).as_posix():p for p in out.rglob("*") if p.is_file()}
    assert set(files)==set(s["files"]),(set(files)^set(s["files"]))
    for k,p in files.items():checked(p.read_bytes(),s["files"][k],k)
    return len(files)

def restore(group,out,ring,temp,images=None,shared=None):
    out.mkdir(exist_ok=True,parents=True)
    if any(out.iterdir()):raise ValueError("output must be empty: "+str(out))
    if group=="inputs":return restore_inputs(out,ring,temp)
    raw,enc=images or image_objects(ring)
    write(out,contents(OBJ/(group+"-records.tar.xz")))
    if group=="literal":
        (out/"candidate.patch.gz").write_bytes((HERE/"literal.patch.gz").read_bytes());literal_archive(out/"images.tar.xz",raw,enc)
    elif group=="checksum":
        (out/"candidate.patch").write_bytes(gzip.decompress((HERE/"checksum.patch.gz").read_bytes()))
        if shared is None:restore_inputs(out/"inputs",ring,temp)
        else:
            i=out/"inputs";i.mkdir(exist_ok=True)
            for f in shared.iterdir():
                try:os.link(f,i/f.name)
                except OSError:(i/f.name).write_bytes(f.read_bytes())
        spec=read(HERE/"image-storage.json")
        for name,r in spec["checksum_gzip"].items():
            b=raw["ck-"+name.removesuffix(".gz")];z=zlib.compressobj(4,zlib.DEFLATED,-zlib.MAX_WBITS)
            g=bytes.fromhex(r["header"])+z.compress(b)+z.flush()+struct.pack("<II",zlib.crc32(b),len(b))
            write(out,{"executables/"+name:checked(g,r["sha256"],name)})
    else:raise ValueError(group)
    return original(group,out)

if __name__=="__main__":
    p=argparse.ArgumentParser();p.add_argument("--group",required=True,choices=["inputs","literal","checksum"]);p.add_argument("--output",required=True,type=Path)
    p.add_argument("--ring-package",type=Path);p.add_argument("--scratch",type=Path)
    a=p.parse_args();n=restore(a.group,a.output,ring_location(a.ring_package),a.scratch);print(a.group,n,"verified")
