"""Recompute the screens, recover the four real images, and optionally replay each public row."""
import argparse
import ctypes as C
import gzip
import hashlib
import json
import os
from pathlib import Path
import statistics
import struct
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
sha = lambda b:hashlib.sha256(b).hexdigest()


def load_archive(file, manifest):
    with tarfile.open(file,"r:xz") as ar:
        members = ar.getmembers()
        assert len(members)==len(manifest) and all(m.isreg() and m.name in manifest for m in members)
        data = {m.name:ar.extractfile(m).read() for m in members}
    assert {k:sha(v) for k,v in data.items()}==manifest
    return data


def check_trees(repo, tmp, index, records):
    repo=Path(subprocess.check_output(["git","-C",repo,"rev-parse","--show-toplevel"],text=True).strip())
    def git(*args, input=None):
        return subprocess.check_output(["git","-C",repo,"-c","core.sparseCheckout=false","-c","index.sparse=false",*args],input=input,env=env)
    obj=tmp/"objects"
    obj.mkdir()
    real=Path(subprocess.check_output(["git","-C",repo,"rev-parse","--path-format=absolute",
             "--git-path","objects"],text=True).strip())
    env=dict(os.environ,GIT_INDEX_FILE=str(tmp/"scratch.index"),GIT_OBJECT_DIRECTORY=str(obj),
             GIT_ALTERNATE_OBJECT_DIRECTORIES=str(real))
    git("read-tree",index["parent"]+":src")
    git("apply","--cached","--whitespace=nowarn","-p1","-",input=records["parent.patch"])
    assert git("write-tree").decode().strip()==index["tree"]
    out={}
    for role in index["roles"]:
        git("read-tree",index["tree"])
        git("apply","--cached","--whitespace=nowarn","-p2","-",input=records[role+"/candidate.patch"])
        tree=git("write-tree").decode().strip()
        build=json.loads(records[role+"/build.json"])
        assert sha(git("show",tree+":zstd.zig"))==build["source"]
        assert sha(git("show",index["tree"]+":zstd.zig"))==build["original"]
        if "module" in build:
            assert sha(git("show",tree+":zstd/incremental/window_sequences.zig"))==build["module"]
        out[role]=tree
    return out


def statistical_rows(records, role, index, plan):
    def get(name):return json.loads(records[role+"/"+name])
    built=get("build.json")
    registered=get("plan.json")
    assert built["src_tree"]==index["tree"] and built["image"]==index["images"][role]
    assert sha(records[role+"/candidate.patch"])==built["patch"]
    assert registered["baseline"]==index["images"]["base"]
    observations=get("public.json")
    steps=json.loads(gzip.decompress(records[role+"/public-steps.json.gz"]))
    assert len(steps)==len(plan)==len(observations["rows"])==22
    assert observations["driver"]==index["images"]["clockless.so"]
    for i,(op,trace,r) in enumerate(zip(plan,steps,observations["rows"])):
        assert r["index"]==i and r["condition"]==op and len(trace)==r["steps"]==r["sample"]["steps"]
        assert sha(json.dumps(trace,separators=(",",":")).encode())==r["trace_sha256"]
        assert sum(t[3] for t in trace)==r["sample"]["read"] and sum(t[4] for t in trace)==r["sample"]["written"]
    visits=[json.loads(l) for l in records[role+"/visits.jsonl"].splitlines()]
    expected=[(e,i,who) for e in range(2) for i in (range(22) if e==0 else range(21,-1,-1))
              for who in (("base","candidate") if e==0 else ("candidate","base"))]
    assert [(v["epoch"],v["row"],v["role"]) for v in visits]==expected
    for v in visits:
        r=observations["rows"][v["row"]]
        assert v["full_bytes_and_guards"] and len(v["samples"])==3
        assert v["wire_sha"]==r["wire_sha"] and v["plain_sha"]==r["plain_sha"]
        for s in v["samples"]:
            assert all(s[k]==z for k,z in r["sample"].items())
            assert 0<s["enabled"]==s["running"] and min(s["instructions"],s["cycles"])>0
    rows=get("results.json")
    for i,row in enumerate(rows):
        med={who:{m:statistics.median(s[m] for v in visits if v["row"]==i and v["role"]==who
                 for s in v["samples"]) for m in ("instructions","cycles")} for who in ("base","candidate")}
        assert row["condition"]==plan[i] and row["row"]==i and row["medians"]==med
        assert all(row[m]==med["candidate"][m]/med["base"][m] for m in ("instructions","cycles"))
    targets=[0,1,8,9]
    extra=[2,3,5,7,10,11,13,15]
    result=get("summary.json")
    assert result["runner"]==index["images"]["pmu.so"] and result["visits"]==len(visits) and result["frames"]==264
    target=statistics.geometric_mean(rows[i]["instructions"] for i in targets)
    extended=statistics.geometric_mean(rows[i]["instructions"] for i in extra)
    weak=[i for i in range(22) if i not in targets and rows[i]["instructions"]>1.02]
    assert result["target_instructions"]==target and result["controls_over_limit"]==weak
    has_extended="additional_instructions" in result
    if has_extended:assert result["additional_instructions"]==extended
    passed=target<=0.8 and (not has_extended or extended<=0.97) and not weak
    assert passed==result["screen_pass"]
    return dict(target_instructions=target,additional_instructions=extended if has_extended else None,
        control_exceptions=weak,steps_per_role=sum(map(len,steps)),passed=passed)


class Sample(C.Structure):
    _fields_=[(k,C.c_uint64) for k in ("ns","cpu_ns","read","written","steps","live","peak","fixed","shifted","shift_calls")]+[("result",C.c_int)]


def replay(assets, objects, records, plan, image_paths):
    ref=assets/"images/libzstd.so.1.6.0"
    reference=C.CDLL(str(ref),mode=C.RTLD_GLOBAL)
    runner=C.CDLL(str(objects/"clockless.so"))
    runner.linked_zstd.restype=C.c_char_p
    assert reference.ZSTD_versionNumber()==10600 and sha(Path(os.fsdecode(runner.linked_zstd())).read_bytes())==sha(ref.read_bytes())
    fn=runner.run
    p,z=C.c_void_p,C.c_size_t
    fn.argtypes=[C.c_char_p,C.c_int,C.c_int,C.c_int,z,p,z,p,z,p,z,z,z,C.POINTER(Sample)]
    fn.restype=C.c_int
    fixed=json.loads((assets.parent/"producer/fixtures.json").read_bytes())["rows"]
    count=0
    for role,image in image_paths.items():
        expected=json.loads(records[role+"/public.json"])["rows"]
        for op,row in zip(plan,expected):
            name=op["case"]
            wire=(assets/"inputs/wire"/(name+".zst")).read_bytes()
            plain=(assets/"inputs"/(name+".raw")).read_bytes()
            assert sha(plain)==row["plain_sha"] and sha(wire)==row["wire_sha"]
            guard=b"\x86"*64
            src=C.create_string_buffer(guard+wire+guard)
            actual=Sample()
            rc=fn(os.fsencode(image),{"owned":0,"bound":1,"stable":2}[op["mode"]],int(op["life"]=="warm"),
                  1,fixed[name]["window"],C.addressof(src)+64,len(wire),plain,len(plain),b"",0,op["ic"],op["oc"],C.byref(actual))
            assert rc==0 and src.raw[:-1]==guard+wire+guard
            assert {key:getattr(actual,key) for key,_ in Sample._fields_}==row["sample"]
            count+=1
    return count


def check_corpus(records, role):
    corpus=json.loads(records[role+"/corpus.json"])
    rows=corpus["rows"]
    assert len(rows)==len({r["wire"] for r in rows})==108 and len({r["corpus"] for r in rows})==12
    steps=0
    for r in rows:
        visits=r["observations"]["candidate"]
        assert len(visits)==2 and visits==r["observations"]["baseline"]
        for v in visits:
            assert v["status"]==1 and v["finish"]==0 and v["read"]==r["wire_bytes"] and v["written"]==r["plain_bytes"]
            steps+=v["steps"]
    return steps


def executable_sections(elf):
    assert elf[:6]==b"\x7fELF\x02\x01" and struct.unpack_from("<HH",elf,16)==(3,62)
    section_offset=struct.unpack_from("<Q",elf,40)[0]
    width,count,names=struct.unpack_from("<HHH",elf,58)
    assert width==64
    sections=[struct.unpack_from("<IIQQQQIIQQ",elf,section_offset+i*width) for i in range(count)]
    strings=elf[sections[names][4]:sections[names][4]+sections[names][5]]
    return {strings[s[0]:strings.index(0,s[0])].decode():s[5] for s in sections if s[2]&4}


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--siblings",type=Path,default=HERE.parent)
    parser.add_argument("--repo",type=Path,default=HERE)
    parser.add_argument("--scratch",type=Path)
    parser.add_argument("--replay",action="store_true")
    args=parser.parse_args()
    if not __debug__:raise SystemExit("Run with Python assertions enabled")
    index=json.loads((HERE/"index.json").read_bytes())
    records=load_archive(HERE/"records.tar.xz",index["entries"])
    packed=load_archive(HERE/"images.tar.xz",index["payloads"])
    clock=args.siblings.resolve()/"block-local-checksum-clock-20261223"
    sealed=(clock/"SHA256SUMS").read_bytes()
    assert sha(sealed)==index["clock_manifest"]
    for line in sealed.decode().splitlines():
        h,n=line.split(maxsplit=1)
        assert (clock/n).resolve().is_relative_to(clock) and sha((clock/n).read_bytes())==h
    plan=json.loads((clock/"plan.json").read_bytes())["rows"]
    result={role:statistical_rows(records,role,index,plan) for role in index["roles"]}
    for role,name,selector in [
            ("local-window-kernel","whole.json","candidate"),("contiguous-history-kernel","whole-general.json","general")]:
        raw=[r for r in json.loads(records["early-stack/"+name]) if r["role"]==selector]
        assert len(raw)==6 and all(r["exit"]==0 for r in raw)
        result[role]["six_guarded_stack_max"]=max(t[0] for r in raw for t in r["counts"][2:])
    for role in index["roles"][2:]:
        raw=[json.loads(line) for line in records[role+"/stack.jsonl"].splitlines()]
        assert len(raw)==6 and all(r["image"]==index["images"][role] for r in raw)
        result[role]["six_guarded_stack_max"]=max(t[0] for r in raw for t in r["measurements"][2:])
    for role in ("contiguous-history-kernel","window-tail-release-screen"):
        result[role]["additional_corpus_steps_per_role"]=check_corpus(records,role)
    last=index["roles"][-1]
    water=json.loads(records[last+"/corpus-stack.json"])
    assert len(water["rows"])==108
    checked=json.loads(records[last+"/corpus.json"])["rows"]
    for r,c in zip(water["rows"],checked):
        assert r["wire"]==c["wire"] and len(r["observations"])==2
        for obs in r["observations"].values():
            assert len(obs)==4 and all(t[1:]==[0,0] for t in obs[2:])
    result[last]["corpus_max_stack"]={k:max(t[0] for r in water["rows"] for t in r["observations"][k][2:])
                                     for k in ("baseline","candidate")}
    with tempfile.TemporaryDirectory(dir=args.scratch) as tmp:
        tmp=Path(tmp)
        trees=check_trees(args.repo.resolve(),tmp,index,records)
        for role,tree in trees.items():result[role]["src_tree"]=tree
        restored=tmp/"pinned"
        subprocess.run([sys.executable,"-B",clock/"verify.py","--siblings",args.siblings.resolve(),
                       "--extract-to",restored],check=True,stdout=subprocess.DEVNULL)
        assets=restored/"assets"
        basis=assets/"images/candidate.so"
        assert sha(basis.read_bytes())==index["images"]["base"]
        base_sections=executable_sections(basis.read_bytes())
        assert all(sha((assets/"images/candidate-huffman.o").read_bytes())==json.loads(records[role+"/build.json"])["linked_huf"] for role in index["roles"])
        objects=tmp/"objects-restored"
        objects.mkdir()
        (objects/"clockless.so").write_bytes(packed["clockless.so"])
        assert all(sha(packed[n])==index["images"][n] for n in ("pmu.so","clockless.so"))
        paths={}
        for role in index["roles"]:
            decoded=subprocess.check_output(["zstd","-qdc","--long=26","--patch-from="+str(basis)],input=packed[role+".zst"])
            assert sha(decoded)==index["images"][role]
            s=executable_sections(decoded)
            result[role]["executable_sections"]=s
            result[role]["executable_bytes_change"]=sum(s.values())-sum(base_sections.values())
            paths[role]=objects/(role+".so")
            paths[role].write_bytes(decoded)
        output=dict(baseline_executable_sections=base_sections,roles=result,
                    replayed_public_rows=replay(assets,objects,records,plan,paths) if args.replay else 0)
        print(json.dumps(output,indent=2))


if __name__=="__main__":
    main()
