"""Verify two frozen single-factor experiments from their original ledgers and runnable images."""
import argparse
import collections
import csv
import gzip
import hashlib
import importlib.util
import json
import os
import re
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
from materialize import HERE,OBJ,checked,contents,dep,image_objects,read,restore,ring_location,sha

def run(root,script):
    r=subprocess.run([sys.executable,"-B",script],cwd=root,capture_output=True,text=True)
    if r.returncode:raise RuntimeError(f"{script} exit {r.returncode}\n{r.stderr[-3000:]}")
    return r.stdout

def blob(kind,b):
    return hashlib.sha1(kind+b" "+str(len(b)).encode()+b"\0"+b).digest()

def src_tree(rows):
    root={}
    for path,(mode,oid) in rows.items():
        entry=root;parts=path.split(b"/")
        for part in parts[:-1]:entry=entry.setdefault(part,{})
        entry[parts[-1]]=(mode,oid)
    def walk(node):
        out=[]
        for k,v in node.items():
            folder=isinstance(v,dict);mode,d=(b"40000",walk(v)) if folder else v
            out.append((k+(b"/" if folder else b""),mode+b" "+k+b"\0"+d))
        return blob(b"tree",b"".join(b for _,b in sorted(out)))
    return walk(root).hex()

def sources(ring,groups,work):
    source=contents(dep(ring,"objects/source.tar.xz"));base=source["src/zstd.zig"]
    allfiles={}
    for e in source["base.src.ls-tree"].rstrip(b"\0").split(b"\0"):
        meta,name=e.split(b"\t",1);mode,kind,oid=meta.split();assert kind==b"blob";allfiles[name]=(mode,bytes.fromhex(oid.decode()))
    original=src_tree(allfiles);assert blob(b"blob",base)==allfiles[b"zstd.zig"][1]
    ids={}
    for role,path in groups.items():
        datum=read(path/"identity.json");assert original==datum["base_src" if role=="literal" else "baseline_src"]
        p=work/("source-"+role);(p/"src").mkdir(parents=True)
        f=p/"src/zstd.zig";f.write_bytes(base);patch=gzip.decompress((HERE/(role+".patch.gz")).read_bytes());assert sha(patch)==datum["patch_sha256"]
        subprocess.run(["git","apply","--whitespace=nowarn","-"],cwd=p,input=patch,check=True)
        b=f.read_bytes();assert [x.relative_to(p).as_posix() for x in p.rglob("*") if x.is_file()]==["src/zstd.zig"]
        changed=allfiles.copy();changed[b"zstd.zig"]=(b"100644",blob(b"blob",b));tr=src_tree(changed)
        if role=="literal":assert sha(b)==datum["candidate_source"]
        else:assert tr==datum["candidate_src"]
        ids[role]=dict(base_src=original,candidate_src=tr,candidate_source_sha256=sha(b),patch_sha256=sha(patch))
    return ids

def literal(p):
    # The original report executes in the restored directory with no source checkout or scratch paths.
    before=(p/"result.json").read_bytes();run(p,"report.py");assert (p/"result.json").read_bytes()==before
    assert (p/"rows.csv").read_bytes()==(HERE/"literal-rows.csv").read_bytes()
    run(p,"images.py")
    rows=read(p/"result.json");good=read(p/"contracts.json");traces=json.loads(gzip.decompress((p/"contract-steps.json.gz").read_bytes()))
    totals=collections.Counter();failures=collections.Counter()
    for row in good["rows"]:
        trace=traces[row["label"]];checked(json.dumps(trace,separators=(",",":")).encode(),row["trace"],row["label"])
        n=sum(e[0]=="step" for e in trace);assert n==row["steps"] and len(trace[-1][3])==row["allocator_events"] and trace[-1][:2]==["closed",0]
        for e in trace:
            if e[0]=="step" and e[3][1]:failures[e[3][1]]+=1
        totals.update(cases=1,steps=n,allocator_events=row["allocator_events"])
    assert len(traces)==totals["cases"]==69 and totals["steps"]==30630 and totals["allocator_events"]==3151
    for prefix in ["dickens-1m","ooffice-1m"]:
        for j in range(1,5):
            m=good["mutations"][f"{prefix}-excess-stream{j}"];assert m["added_unconsumed_bits"]==8 and m["failure"]=="CorruptFrame"
        last=good["mutations"][prefix+"-late-after-published-blocks"];assert last["failure"]=="CorruptFrame" and last["published"]>0
    led=[json.loads(l) for l in (p/"pmu/samples.jsonl").read_text().splitlines()]
    assert len(led)==48 and len(rows)==16 and len(read(p/"fixtures.json")["rows"])==8
    symbols={}
    for entry in read(p/"profiles/symbol-attribution.json"):
        case,role=entry["case"],entry["role"];lines=gzip.decompress((p/"profiles"/(case+"-"+role+".samples.gz")).read_bytes()).decode().splitlines()
        counts=collections.Counter();all_period=0
        for ln in lines:
            fields=ln.strip().split(None,1)
            if len(fields)!=2 or not fields[0].isdigit():continue
            period=int(fields[0]);all_period+=period
            match=re.fullmatch(r"[0-9a-fA-F]+ (.+) \(([^()]+)\)",fields[1])
            if match and Path(match[2]).name==role+".so":counts[re.sub(r"\+0x[0-9a-fA-F]+$","",match[1].strip())]+=period
        assert dict(counts)==dict(entry["symbols"]) and sum(counts.values())==entry["image_period"] and all_period==entry["all_period"]
        symbols[case+"-"+role]={name:sum(c for sym,c in counts.items() if name in sym)/sum(counts.values()) for name in ("HuffmanLiteralCursor.readSymbol","copyLiteralsFromHuffmanState")}
    return dict(**totals,pmu_pairs=len(led),eight_wire_conditions=len(rows),step_errors=dict(failures),sampled_symbol_fractions=symbols,elf_objects=len(read(p/"images.json")["sha256"]),
                ooffice_full_4k=next({k:r[k] for k in ["four_sequence_blocks","staged_blocks","staged_literals","available_four_literals","instructions_ratio","cycles_ratio"]} for r in rows if r["case"]=="ooffice-full" and r["input_bytes"]==4096))

def checksum(p):
    run(p,"verify.py")
    assert (p/"results.csv").read_bytes().replace(b"\r\n",b"\n")== (HERE/"checksum-rows.csv").read_bytes()
    ready=read(p/"ready.json");groups={};actual_faults={}
    for tag,key in [("owned","base-report.json"),("bound_stable","state-report.json"),("fault","fault-report.json")]:
        cases=read(p/key);cases=cases["cases"] if tag=="owned" else cases
        steps=0
        for name,record in cases.items():
            body=gzip.decompress((p/"observations"/(name+".jsonl.gz")).read_bytes());checked(body,record["trace_sha256"],name)
            transcript=[json.loads(x) for x in body.splitlines()];seq=[x for x in transcript if x[0]=="step"]
            assert len(seq)==record["steps" if tag=="owned" else "public_steps"];steps+=len(seq)
            if tag=="fault":
                fail=record["failure"];events=[s for s in seq if s[1][1]]
                assert events and any(s[1][1]==fail["error"] and s[1][0][11:13]==[fail["input_offset"],fail["output_offset"]] for s in events)
                first=events[0];rv=first[1][0];hash_state=first[1][5]
                observed=[first[3]+rv[2],hash_state[0]+hash_state[1]]
                assert observed==[fail["published"],fail["hashed_bytes"]] and first[2]+rv[1]==fail["public_input"] and rv[2]==fail["last_writes"]
                actual_faults[name]=observed
        groups[tag]=dict(cases=len(cases),steps=steps)
    assert [(g["cases"],g["steps"]) for g in groups.values()]==[(82,45092),(18,13239),(8,56)]
    data=read(p/"counts.json");off=[s for s in data if s["flag"]=="off"];assert all(r["audit"]["sequence_calls"]==r["audit"]["other_calls"]==0 for r in off)
    raw=[json.loads(l) for l in (p/"pmu-samples.jsonl").read_text().splitlines()]
    assert sum(len(r["samples"]) for r in raw)==384
    return dict(cases=groups,real_public_decodes=len(read(p/"public.json")),real_count_pairs=len(data)//2,pmu_children=len(raw),pmu_groups=384,
                elf_objects=len(read(p/"identity.json")["images"]),observed_faults=actual_faults,group_ratios=ready["cpu5_group_ratios"])

def main():
    parser=argparse.ArgumentParser();parser.add_argument("--ring-package",type=Path);parser.add_argument("--scratch",type=Path)
    parser.add_argument("--replay",action="store_true",help="decode eight restored frames with original shared objects and run existing directed executables; no clocks or performance counters")
    a=parser.parse_args();ring=ring_location(a.ring_package)
    manifest=HERE/"SHA256SUMS"
    if not manifest.is_file():raise ValueError("missing SHA256SUMS")
    for l in manifest.read_text().splitlines():
        h,f=l.split("  ",1);checked((HERE/f).read_bytes(),h,f)
    with tempfile.TemporaryDirectory(dir=a.scratch,prefix="vort-push-buffered-") as td:
        w=Path(td);os.environ["TMPDIR"]=str(w);shared=w/"shared";n=restore("inputs",shared,ring,w)
        graph=image_objects(ring);groups={k:w/k for k in ("literal","checksum")}
        original={k:restore(k,p,ring,w,graph,shared) for k,p in groups.items()}
        rr=dict(original_files=original,common_cases=n,materialized_raw_and_wires=len(list(shared.iterdir())),sources=sources(ring,groups,w),
                literal=literal(groups["literal"]),checksum=checksum(groups["checksum"]))
        if a.replay:
            from native_replay import run as live
            rr["native_replay"]=live(groups,shared,*graph,w)
        print(json.dumps(rr,indent=2))

if __name__=="__main__":main()
