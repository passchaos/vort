"""Package the three sealed ring-only evidence directories without rebuilding a codec."""
import argparse
import concurrent.futures
import gzip
import hashlib
import io
import json
import lzma
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
BASE="273cc7a4f2e99630d2b5badda60684e8ca07103d"
CAND="d9bd50d320b2b4448e56c22ffdc89f5567690cc8"
ORIGINALS={"push":"zstd-push-owned-history-20261222","contract":"zstd-push-owned-history-contract-20261222","cross":"zstd-push-owned-history-cross-20261222"}

def sha(b):return hashlib.sha256(b).hexdigest()
def save(p,o):p.write_text(json.dumps(o,indent=2)+"\n")
def deterministic_tar(path,files,preset=4):
    with tarfile.open(path,"w:xz",preset=preset) as t:
        for name,b in sorted(files.items()):
            m=tarfile.TarInfo(name);m.size=len(b);m.mode=0o644;m.mtime=0
            t.addfile(m,io.BytesIO(b))

def compress_delta(base,variant,target):
    subprocess.run(["zstd","-q","-f","-15","--long=26","--patch-from="+str(base),str(variant),"-o",str(target)],check=True)

def raw_archive(src):
    with tarfile.open(src,"r:xz") as t:return {m.name:t.extractfile(m).read() for m in t if m.isfile()}

def receipts(args,group):
    src=args.data/ORIGINALS[group]; table={}
    for f in sorted(src.rglob("*")):
        if not f.is_file() or "__pycache__" in f.parts:continue
        name=f.relative_to(src).as_posix()
        if group=="push" and name in ["candidate.patch","inputs.tar.xz","executed-images.tar.xz","memory/executed-images.tar.xz"]:continue
        if group=="contract" and name in ["images.tar.xz"]:continue
        if group=="cross" and name.startswith("images/"):continue
        table[name]=f.read_bytes()
    deterministic_tar(HERE/"objects"/(group+"-records.tar.xz"),table)
    if group=="contract":shutil.copyfile(src/"images.tar.xz",HERE/"objects/contract-images.tar.xz")
    if group=="push":
        b=(src/"candidate.patch").read_bytes()
        (HERE/"candidate.patch.gz").write_bytes(gzip.compress(b,mtime=0))
        shutil.copyfile(src/"executed-images.tar.xz",HERE/"objects/push-images.tar.xz")
        shutil.copyfile(src/"memory/executed-images.tar.xz",HERE/"objects/push-memory-images.tar.xz")
        (HERE/"rows.csv").write_bytes((src/"supplement/per-row.csv").read_bytes().replace(b"\r\n",b"\n"))
        shutil.copyfile(src/"supplement/combined.json",HERE/"results.json")

def wirepack(args,stage):
    src=args.data/ORIGINALS["push"];allfiles=raw_archive(src/"inputs.tar.xz")
    work=stage/"wire";work.mkdir()
    table={};spec={}
    for name,b in allfiles.items():
        if not name.startswith("wire/"):continue
        (work/Path(name).name).write_bytes(b)
    for corpus in ["dickens","ooffice"]:
        base=work/(corpus+"-full.zst");table[base.name]=base.read_bytes()
        for form in ["1m","dict"]:
            v=work/(corpus+"-"+form+".zst");delta=work/(v.name+".delta")
            compress_delta(base,v,delta);table[delta.name]=delta.read_bytes()
            spec[v.name]={"against":base.name,"delta":delta.name}
    deterministic_tar(HERE/"objects/wires.tar.xz",table,preset=3)
    save(HERE/"wire-storage.json",dict(deltas=spec,original_archive=sha((src/"inputs.tar.xz").read_bytes()),original_members={k:sha(b) for k,b in allfiles.items()}))

def crosspack(args,stage):
    src=args.data/ORIGINALS["cross"]/"images"; work=stage/"cross";work.mkdir();table={};items={}
    for target in ("x86-linux-musl","aarch64-linux-musl","wasm32-wasi"):
        for role in ("base","candidate","diag"):
            n=role+"-"+target;g=(src/(n+".gz")).read_bytes();data=gzip.decompress(g)
            p=work/n;p.write_bytes(data)
            spec=dict(sha256=sha(data),original_gzip=sha(g),gzip_header=g[:10].hex())
            if role=="base":table[n]=data
            else:
                dep=("base" if role=="candidate" else "candidate")+"-"+target
                delta=work/(n+".delta");compress_delta(work/dep,p,delta);table[delta.name]=delta.read_bytes();spec.update(against=dep,delta=delta.name)
            items[n]=spec
    deterministic_tar(HERE/"objects/cross-images.tar.xz",table,preset=6)
    save(HERE/"cross-storage.json",items)

def sourcepack(args):
    def git(*v):return subprocess.check_output(["git","-C",str(args.repo),*v])
    files=["src/zstd.zig","src/zstd/decode/stable_driver.zig"];members={name:git("show",BASE+":"+name) for name in files}
    members["base.src.ls-tree"]=git("ls-tree","-rz",BASE+":src");members["candidate.src.ls-tree"]=git("ls-tree","-rz",CAND+":src")
    deterministic_tar(HERE/"objects/source.tar.xz",members,preset=6)
    upstream=args.repo/"docs/performance/zstd/reference-implementation-study-20261222/upstream"
    orig=json.loads((upstream/"sources.json").read_bytes()); source=raw_archive(upstream/"source-files.tar.xz")
    paths={"facebook/lib/decompress/zstd_decompress.c":[[2033,2048],[2056,2080],[2184,2209],[2235,2239],[2281,2289],[2314,2336]],
           "facebook/lib/zstd.h":[[2501,2519]],"klauspost/zstd/history.go":[[89,123]],"klauspost/zstd/decoder.go":[x["lines"] for x in orig["files"]["klauspost/zstd/decoder.go"]["passages"] if "ring" in x["finding"]]}
    tips={}
    for name,ranges in paths.items():
        b=source[name];spec=orig["files"][name];assert sha(b)==spec["sha256"]
        ls=b.splitlines(keepends=True)
        tips[name]=dict(sha256=sha(b),url=spec["url"],passages=[dict(begin=i,end=j,sha256=sha(b"".join(ls[i-1:j])),text=b"".join(ls[i-1:j]).decode()) for i,j in ranges])
    save(HERE/"references.json",dict(archive_sha256=sha((upstream/"source-files.tar.xz").read_bytes()),source_manifest=sha((upstream/"sources.json").read_bytes()),
         study_path="docs/performance/zstd/reference-implementation-study-20261222/upstream",revisions=orig["revisions"],files=tips))

def main():
    p=argparse.ArgumentParser();p.add_argument("--data",required=True,type=Path);p.add_argument("--repo",required=True,type=Path);p.add_argument("--temp",type=Path,default=Path("/dev/shm"))
    a=p.parse_args();(HERE/"objects").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=a.temp) as tmp,concurrent.futures.ThreadPoolExecutor(max_workers=3) as ex:
        jobs=[ex.submit(receipts,a,k) for k in ORIGINALS]+[ex.submit(wirepack,a,Path(tmp)),ex.submit(crosspack,a,Path(tmp)),ex.submit(sourcepack,a)]
        for job in jobs:job.result()
if __name__=="__main__":main()
