"""Review every measured control against the same production ELF before release."""
import csv
import hashlib
import json
from pathlib import Path
import subprocess
import sys

here=Path(__file__).resolve().parent
root=here.parent
identity=json.loads((here/"identity.json").read_bytes())

def load(path):
    return json.loads(path.read_bytes())

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def evidence(name):
    folder=root/name
    receipt=load(folder/"completed-phases.json")
    assert (sha(folder/"per-row.csv"),sha(folder/"summary.json"))==(receipt["per_row_sha256"],receipt["summary_sha256"])
    for part in receipt["phases"]:
        plan=load(folder/part/"plan.json")
        assert plan["sha256"]["candidate"]==identity["clock_elf"] and plan["patch_sha256"]==identity["patch_sha256"]
    subprocess.run(["taskset","-c","1,9",sys.executable,"-B","analyze.py",*receipt["phases"]],cwd=folder,check=True)
    summary=load(folder/"summary.json")
    assert summary["planned"]==summary["sampled"] and not summary["incomplete"]
    with (folder/"per-row.csv").open(newline="") as f:
        rows={r["condition"]:float(r["direct"]) for r in csv.DictReader(f)}
    return summary,rows,receipt

primary,rows,main_sha=evidence("zstd-stream-first-block-clock-20261222")
extended,other,ext_sha=evidence("zstd-stream-first-block-extended-20261222")
assert primary["sampled"]==320 and extended["sampled"]==288
confirmed={}
receipts={}
failed={}
for folder in sys.argv[1:]:
    summary,estimates,receipts[folder]=evidence(folder)
    for name,value in estimates.items():
        confirmed[name]=min(confirmed.get(name,value),value)
        if value<.98:
            failed["confirmation/"+folder+"/"+name]=value
for label,result in (("primary",rows),("extended",other)):
    for name,value in result.items():
        if value<.98 and confirmed.get(name,0)<.98:
            failed[label+"/"+name]=value
for name in ("original-64k","independent-offset"):
    est,lo,hi=primary["groups"][name]["direct"]
    if est<1.03 or lo<=1:
        failed["group/"+name]=[est,lo,hi]
dickens="dickens.65536.L3.cap65536-staging"
repaired="dickens.1048576.L19.cap65536-staging"
if rows[dickens]<1.20 or confirmed.get(dickens,0)<1.20:
    failed["Dickens 64 KiB target"]=[rows[dickens],confirmed.get(dickens)]
if confirmed.get(repaired,0)<.98:
    failed["earlier repeated multi-block regression"]=confirmed.get(repaired)
record=dict(candidate=identity["revision"],src_tree=identity["src"],clock_elf=identity["clock_elf"],
            primary=main_sha,extended=ext_sha,confirmations=receipts,primary_weak=primary["below_floor"],
            extended_weak=extended["below_floor"],confirmed=confirmed,unresolved=failed,passed=not failed)
(here/"performance.json").write_text(json.dumps(record,indent=2)+"\n")
print("performance pass",not failed,"unresolved",failed,flush=True)
