"""Pack the two independently sealed experiments. Only this reconstruction step uses BSDIFF40 encoding."""
import argparse
import concurrent.futures
import gzip
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
OBJ=HERE/"objects"
LITERAL="zstd-push-owned-literal-spare-20261223"
CHECKSUM="zstd-push-checksum-span-20261223"
RING="push-owned-history-screen-20261222"

def sha(b):return hashlib.sha256(b).hexdigest()
def save(p,v):p.write_text(json.dumps(v,indent=2)+"\n")
def load(p):return json.loads(p.read_bytes())
def tarout(p,items,preset=4,mode=0o644):
    with tarfile.open(p,"w:xz",preset=preset) as t:
        for k,b in sorted(items.items()):
            m=tarfile.TarInfo(k);m.mtime=0;m.mode=mode;m.size=len(b);t.addfile(m,io.BytesIO(b))
def tarin(p):
    with tarfile.open(p,"r:xz") as t:return {m.name:t.extractfile(m).read() for m in t if m.isfile()}

def encode(args):
    data=args.data.resolve();ring=args.ring.resolve();w=args.workspace.resolve();w.mkdir(exist_ok=True,parents=True);OBJ.mkdir(exist_ok=True)
    lit=data/LITERAL;ck=data/CHECKSUM
    groups={"literal":lit,"checksum":ck}
    dependency={}
    def take(rel):
        f=ring/rel;dependency[rel]=sha(f.read_bytes());return f
    take("wire-storage.json");take("objects/wires.tar.xz");take("objects/source.tar.xz")
    save(HERE/"inputs.json",load(ck/"matrix-inputs.json")["rows"])
    extra=("mozilla-slice","mr-slice","reymont-slice","samba-slice")
    tarout(OBJ/"slice-wires.tar.xz",{case+".on":(ck/"inputs"/(case+".on")).read_bytes() for case in extra},preset=1)
    previous=tarin(take("objects/push-images.tar.xz"))
    basis=tarin(take("objects/contract-images.tar.xz"))
    raw={"prior-push":previous["base.so"],"prior-contract":basis["base.so"],"prior-reference":previous["libzstd.so.1.6.0"],"prior-runner":previous["runner.so"]}
    original_lit=tarin(lit/"images.tar.xz")
    retained={}
    for k,b in original_lit.items():
        if k.endswith(".delta"):retained["literal/"+k]=b
        else:raw["lit-"+k]=b
    for file in (ck/"executables").glob("*.gz"):raw["ck-"+file.stem]=gzip.decompress(file.read_bytes())
    edges={"lit-base.so":"prior-push","lit-base-contract.so":"prior-contract","lit-counted.so":"prior-runner",
           "ck-base-push.so":"lit-base.so","ck-candidate-push.so":"ck-base-push.so","ck-base-observe.so":"ck-base-push.so","ck-candidate-observe.so":"ck-candidate-push.so",
           "ck-base-contract.so":"lit-base-contract.so","ck-candidate-contract.so":"ck-base-contract.so","ck-base-state.so":"ck-base-contract.so",
           "ck-candidate-state.so":"ck-candidate-contract.so","ck-base-fault.so":"ck-base-state.so","ck-candidate-fault.so":"ck-candidate-state.so",
           "ck-directed":None,"ck-ignore-checksum-directed":"ck-directed","ck-pmu-runner.so":"prior-runner","ck-reference.so":"prior-reference"}
    assert set(edges)==set(raw)-{n for n in raw if n.startswith("prior-")}
    for n,b in raw.items():(w/n).write_bytes(b)
    def make(item):
        n,base=item
        if base is None:return n,("raw",raw[n])
        if raw[n]==raw[base]:return n,("same",b"")
        ps=w/(n+".bsdiff")
        subprocess.run([args.bsdiff,str(w/base),str(w/n),str(ps)],check=True)
        delta=ps.read_bytes()
        if len(delta)>len(raw[n]):return n,("raw",raw[n])
        return n,("bsdiff",delta)
    nodes={}
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        # Process ELF inputs on the externally fixed affinity set.
        for n,(method,stored) in pool.map(make,edges.items()):
            key=n+(".bsdiff" if method=="bsdiff" else ".raw")
            if method!="same":retained[key]=stored
            nodes[n]=dict(against=edges[n],method=method,member=None if method=="same" else key,bytes=len(raw[n]),sha256=sha(raw[n]))
    tarout(OBJ/"images.tar.xz",retained,preset=5)
    save(HERE/"image-storage.json",dict(nodes=nodes,literal_archive_sha=sha((lit/"images.tar.xz").read_bytes()),
             literal_members={k:sha(b) for k,b in original_lit.items()},checksum_gzip={f.name:dict(sha256=sha(f.read_bytes()),header=f.read_bytes()[:10].hex()) for f in sorted((ck/"executables").glob("*.gz"))}))
    canon={}
    for name,src in groups.items():
        allfiles=sorted(f for f in src.rglob("*") if f.is_file() and "__pycache__" not in f.parts)
        canon[name]={"files":{str(f.relative_to(src)):sha(f.read_bytes()) for f in allfiles},"original_manifest_sha":sha((src/"SHA256SUMS").read_bytes())}
        meta={}
        for f in allfiles:
            key=f.relative_to(src).as_posix()
            if name=="literal" and key in ("images.tar.xz","candidate.patch.gz"):continue
            if name=="checksum" and (key=="candidate.patch" or key.startswith(("executables/","inputs/"))):continue
            meta[key]=f.read_bytes()
        tarout(OBJ/(name+"-records.tar.xz"),meta,preset=5)
    save(HERE/"originals.json",canon)
    (HERE/"literal.patch.gz").write_bytes((lit/"candidate.patch.gz").read_bytes())
    (HERE/"checksum.patch.gz").write_bytes(gzip.compress((ck/"candidate.patch").read_bytes(),mtime=0))
    for k,s,n in [("literal",lit,"rows.csv"),("checksum",ck,"results.csv")]:
        (HERE/(k+"-rows.csv")).write_bytes((s/n).read_bytes().replace(b"\r\n",b"\n"))
    save(HERE/"dependency.json",dict(published_package=RING,commit="41cfef6cf168fc93bb11d29b30bf39f4c6ec2991",files=dependency))
if __name__=="__main__":
    p=argparse.ArgumentParser();p.add_argument("--data",required=True,type=Path);p.add_argument("--ring",required=True,type=Path);p.add_argument("--workspace",required=True,type=Path);p.add_argument("--bsdiff",default="bsdiff")
    encode(p.parse_args())
