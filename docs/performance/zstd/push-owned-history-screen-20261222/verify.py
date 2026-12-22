"""Recompute statistics, source trees, per-step contracts and target transcripts from the sealed objects."""
import argparse
import concurrent.futures
import csv
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from materialize import HERE,OBJ,digest,manifest,read,read_tar,restore


def git_hash(kind,data):
    return hashlib.sha1(kind+b" "+str(len(data)).encode()+b"\0"+data).digest()


def tree(raw):
    leaves={};root={}
    for entry in raw.rstrip(b"\0").split(b"\0"):
        meta,name=entry.split(b"\t",1);mode,kind,oid=meta.split();assert kind==b"blob"
        leaves[name]=(mode,oid);parent=root
        elems=name.split(b"/")
        for part in elems[:-1]:parent=parent.setdefault(part,{})
        parent[elems[-1]]=(mode,bytes.fromhex(oid.decode()))
    def encode(node):
        rows=[]
        for k,v in node.items():
            directory=isinstance(v,dict)
            mode,obj=(b"40000",encode(v)) if directory else v
            rows.append((k+(b"/" if directory else b""),mode+b" "+k+b"\0"+obj))
        return git_hash(b"tree",b"".join(value for _,value in sorted(rows)))
    return encode(root).hex(),leaves


def sources(dirroot,identity):
    archived=read_tar(OBJ/"source.tar.xz")
    previous,pleaves=tree(archived.pop("base.src.ls-tree"));candidate,cleaves=tree(archived.pop("candidate.src.ls-tree"))
    assert previous==identity["base_src"] and candidate==identity["candidate_src"]
    changes=set(k for k in set(pleaves)|set(cleaves) if pleaves.get(k)!=cleaves.get(k))
    assert changes=={b"zstd.zig",b"zstd/decode/stable_driver.zig",b"zstd/incremental/owned_history.zig",b"zstd/incremental/owned_history_tests.zig"}
    for name,b in archived.items():
        assert git_hash(b"blob",b).hex().encode()==pleaves[name.removeprefix("src/").encode()][1]
        p=dirroot/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(b)
    patch=gzip.decompress((HERE/"candidate.patch.gz").read_bytes());assert digest(patch)==identity["patch_sha256"]
    subprocess.run(["git","apply","--whitespace=nowarn","-"],cwd=dirroot,input=patch,check=True)
    for name in changes:assert git_hash(b"blob",(dirroot/"src"/os.fsdecode(name)).read_bytes()).hex().encode()==cleaves[name][1]
    return {"base_src":previous,"candidate_src":candidate,"changed_files":len(changes),"base_blobs":len(pleaves),"candidate_blobs":len(cleaves)}


def upstream():
    refs=read(HERE/"references.json")
    for spec in refs["files"].values():
        for p in spec["passages"]:assert p["end"]-p["begin"]+1==len(p["text"].splitlines()) and digest(p["text"].encode())==p["sha256"]
    choices=[HERE.parent/"reference-implementation-study-20261222/upstream"]
    repo=subprocess.run(["git","-C",str(HERE),"rev-parse","--show-toplevel"],capture_output=True,text=True)
    if repo.returncode==0:choices.append(Path(repo.stdout.strip())/refs["study_path"])
    lib=next((p for p in choices if (p/"source-files.tar.xz").is_file()),None)
    if lib:
        assert digest((lib/"source-files.tar.xz").read_bytes())==refs["archive_sha256"] and digest((lib/"sources.json").read_bytes())==refs["source_manifest"]
        b=read_tar(lib/"source-files.tar.xz")
        for name,r in refs["files"].items():
            assert digest(b[name])==r["sha256"]
            lines=b[name].splitlines(keepends=True)
            for p in r["passages"]:assert b"".join(lines[p["begin"]-1:p["end"]]).decode()==p["text"]
    return {"archived_excerpts":sum(len(s["passages"]) for s in refs["files"].values()),"published_source_archive_verified":bool(lib)}


def runner(cwd,name,*args):
    p=subprocess.run([sys.executable,"-B",str(cwd/name),*args],cwd=cwd,capture_output=True,text=True,env=os.environ|{"PYTHONDONTWRITEBYTECODE":"1"})
    if p.returncode:raise RuntimeError(f"{name} failed ({p.returncode}): {p.stdout[-3000:]} {p.stderr[-3000:]}")
    return p.stdout


def main():
    ap=argparse.ArgumentParser();ap.add_argument("--replay",action="store_true",help="execute the five native contract bridges and nine cross-target images")
    ap.add_argument("--scratch",type=Path,default=None,help="executable scratch filesystem; defaults to TMPDIR")
    a=ap.parse_args()
    if not (HERE/"SHA256SUMS").is_file():raise RuntimeError("missing package manifest")
    manifest(HERE,HERE/"SHA256SUMS")
    with tempfile.TemporaryDirectory(dir=a.scratch,prefix="vort-ring-screen-") as tmp:
        root=Path(tmp);os.environ["TMPDIR"]=str(root);groups=["push","contract","cross"]; where={k:root/k for k in groups}
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as ex:
            futures=[ex.submit(restore,k,where[k],root) for k in groups]
            manifests=dict(zip(groups,[j.result() for j in futures]))
        push=where["push"];contract=where["contract"];cross=where["cross"]
        identity=read(push/"identity.json");src=sources(root/"src-verify",identity)
        # Original oracles rebuild packaged inputs/actual ELF and stage-one qualified statistics.
        runner(push,"replay.py","verify")
        runner(push,"supplement/verify.py")
        result=read(push/"supplement/combined.json")
        assert result==read(HERE/"results.json") and result["complete"] and not result["passes"]
        assert len(result["rows"])==12 and all(r["phase1"]+r["phase2"]==5 for r in result["rows"])
        lf=(push/"supplement/per-row.csv").read_bytes().replace(b"\r\n",b"\n")
        assert lf==(HERE/"rows.csv").read_bytes() and b"\r" not in lf and len(list(csv.DictReader(io.StringIO(lf.decode()))))==12
        slots=read(push/"supplement/counts.json");assert slots["qualified"]==60
        assert len(result["controls_below_floor"])==3
        runner(contract,"verify.py",*(["--replay"] if a.replay else []))
        ready=read(contract/"ready.json")
        assert ready["cases"]==86 and ready["steps"]==37086 and ready["allocator_events"]==1740 and ready["candidate_src"]==src["candidate_src"]
        saved=(cross/"summary.json").read_bytes();runner(cross,"verify.py");assert (cross/"summary.json").read_bytes()==saved
        summary=read(cross/"summary.json");assert len(summary)==3 and all(len(v)==3 for v in summary.values())
        target_replay=None
        if a.replay:
            live=json.loads(runner(cross,"replay.py"));prior=read(cross/"replay.json")
            assert live==prior
            target_replay=len(live)
        out=dict(result="rejected",manifests=manifests,sources=src,references=upstream(),original_and_supplement_slots=slots,
            candidate_over_base=result["primary"],paired_ci=result["primary_ci"],candidate_over_libzstd=result["primary_reference"],
            controls_below_floor=result["controls_below_floor"],contracts=ready["cases"],contract_steps=ready["steps"],
            cross_images=sum(map(len,summary.values())),native_live_replay=a.replay,cross_live_replay=target_replay)
        print(json.dumps(out,indent=2))

if __name__=="__main__":main()
