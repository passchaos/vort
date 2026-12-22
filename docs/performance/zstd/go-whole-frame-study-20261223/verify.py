"""Restore all original visits, decode all immutable wires and recompute matched statistics."""
import argparse
import csv
import hashlib
import io
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tarfile
import tempfile

from statistics_whole import calculate, encode

ROOT = Path(__file__).resolve().parent
OBJ = ROOT / "objects"
ROLES = ("vort", "go", "libzstd")

def digest(raw):
    return hashlib.sha256(raw).hexdigest()

def load(path):
    return json.loads(path.read_bytes())

def archive(path):
    files = {}
    with tarfile.open(path, "r:xz") as tar:
        for member in tar:
            name = Path(member.name)
            if not member.isfile() or name.is_absolute() or ".." in name.parts or member.name in files:
                raise ValueError(member.name)
            files[member.name] = tar.extractfile(member).read()
    return files

def store(where, files):
    for name, value in files.items():
        p = where / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(value)

def prior_root():
    for parent in (ROOT.parent, ROOT.parent.parent / "zstd"):
        if (parent / "push-owned-history-screen-20261222").is_dir():
            return parent
    raise FileNotFoundError("The published sibling Zstd performance packages are required")

def published(pub, relative):
    path = pub / relative
    if not path.exists() and relative.startswith("push-buffered-output-study-20261223/") and ROOT.parent.name == "data":
        path = ROOT.parent / "zstd-push-buffered-output-study-handoff-20261223" / Path(relative).relative_to("push-buffered-output-study-20261223")
    return path

def restore_inputs(out, dep):
    cases = load(ROOT / "fixtures.json")["rows"]
    full = archive(dep / "objects/wires.tar.xz")
    extra = {n.removesuffix(".on") + ".zst": wire for n,wire in archive(published(dep.parent, "push-buffered-output-study-20261223/objects/slice-wires.tar.xz")).items()}
    info = load(dep / "wire-storage.json")
    target = out / "inputs"
    target.mkdir()
    for case, row in cases.items():
        name = case + ".zst"
        dest = target / name
        if name in extra:
            wire = extra[name]
        elif name in full:
            wire = full[name]
        else:
            delta = info["deltas"][name]
            prior = target / delta["against"]
            if not prior.exists():
                prior.write_bytes(full[delta["against"]])
            wire = subprocess.check_output(["zstd", "-qdc", "--long=26", "--patch-from=" + str(prior)], input=full[delta["delta"]])
        dest.write_bytes(wire)
        raw = subprocess.check_output(["zstd", "-qdc", str(dest)])
        assert len(wire) == row["wire_bytes"] and digest(wire) == row["wire_sha"]
        assert len(raw) == row["size"] and digest(raw) == row["raw_sha"]
        (target / (case + ".raw")).write_bytes(raw)
    return cases

def prior_push(root, result):
    pub = root / "push-owned-history-screen-20261222"
    with (pub / "rows.csv").open() as f:
        rows = [r for r in csv.DictReader(f) if r["group"] == "primary-4k"]
    assert len(rows) == 4 and all(r["mode"] == "owned" and r["life"] == "warm" and r["ic"] == r["oc"] == "4096" for r in rows)
    return {
        "cases": [r["case"] for r in rows],
        "push_baseline_over_libzstd": statistics.geometric_mean(float(r["base_mibs"]) / float(r["ref_mibs"]) for r in rows),
        "push_rejected_ring_over_libzstd": statistics.geometric_mean(float(r["candidate_over_ref"]) for r in rows),
        "whole_baseline_over_libzstd": statistics.geometric_mean(result["wall_ns"][r["case"]]["vort_over_libzstd"]["geomean"] for r in rows),
    }

def table(result, fixtures):
    out = io.StringIO()
    w = csv.writer(out, lineterminator="\n")
    w.writerow(["case","level","bytes","wire_bytes","window","clock","vort_mibs","go_mibs","libzstd_mibs","vort_over_libzstd","vort_over_go","go_over_libzstd","vort_over_libzstd_epoch_min","vort_over_libzstd_epoch_max"])
    for case,r in fixtures.items():
        for clock in ("wall_ns","thread_ns"):
            a = result[clock][case]
            w.writerow([case,r["level"],r["size"],r["wire_bytes"],r["window"],clock,*[f"{a['mib_per_s'][role]:.8f}" for role in ROLES],*[f"{a[p]['geomean']:.9f}" for p in ("vort_over_libzstd","vort_over_go","go_over_libzstd")],f"{a['vort_over_libzstd']['min']:.9f}",f"{a['vort_over_libzstd']['max']:.9f}"])
    return out.getvalue()

def verify(out, execute, cpu, studies):
    pub = prior_root()
    wanted = load(ROOT / "identity.json")
    for line in (ROOT / "SHA256SUMS").read_text().splitlines():
        h, p = line.split("  ", 1)
        assert digest((ROOT / p).read_bytes()) == h, p
    for name, hx in wanted["published_dependencies"].items():
        assert digest(published(pub, name).read_bytes()) == hx, name
    for n,hx in wanted["native_sources"].items():
        assert digest((ROOT / "drivers" / n).read_bytes()) == hx, n
    rec = archive(OBJ / "visits.tar.xz")
    assert {n:digest(b) for n,b in rec.items()} == wanted["archive_members"]
    store(out, rec)
    plan = json.loads(rec["plan.json"])
    data = [json.loads(l) for l in rec["visits.jsonl"].splitlines()]
    initial = [json.loads(l) for l in rec["initial-rusage-visits.jsonl"].splitlines()]
    ip = json.loads(rec["initial-plan.json"])
    sched = [(g["epoch"],g["case"],r) for g in ip["groups"] for r in g["roles"]]
    stop = json.loads(rec["initial-clock.json"])
    assert len(initial)==stop["completed"]==16 and list(sched[16])==stop["next"]
    assert [(r["epoch"],r["case"],r["role"]) for r in initial]==sched[:16]
    cases = restore_inputs(out, pub / "push-owned-history-screen-20261222")
    result = calculate(plan, data, cases)
    assert encode(result) == (ROOT / "statistics.json").read_text()
    assert table(result, cases) == (ROOT / "rows.csv").read_text()
    assert prior_push(pub, result) == load(ROOT / "push-context.json")
    for f in ("statistics.json","rows.csv","push-context.json"):
        (out / f).write_bytes((ROOT / f).read_bytes())
    src = archive(pub / "reference-implementation-study-20261222/upstream/source-files.tar.xz")
    proof = load(ROOT / "go-source.json")
    assert len(proof["matched"])==11 and len(proof["omitted_generator"])==1
    for rel, record in proof["matched"].items():
        assert digest(src[record["archive"]])==record["sha256"]
        pkg, name = rel.split("/",1)
        assert record["compiled"] == (name in proof["default_build_files"][pkg]["GoFiles"])
    go_payload = archive(OBJ / "go-module-proof.tar.xz")
    assert b"github.com/klauspost/compress v1.21.0 "+proof["module_sum"].encode() in go_payload["probe.sum"]
    paths = archive(OBJ / "whole-images.tar.xz")
    lib = "libzstd.so.1.6.0"
    paths[lib] = archive(pub / "push-owned-history-screen-20261222/objects/push-images.tar.xz")[lib]
    originals = wanted["images"]
    assert set(paths)==set(originals)
    for n,b in paths.items():
        assert digest(b)==originals[n]["sha256"] and len(b)==originals[n]["size"]
    store(out / "bin",paths)
    for n in ("go-probe","whole"):
        (out/"bin"/n).chmod(0o755)
    (out/"bin/libzstd.so.1").symlink_to(lib)
    replays = 0
    if execute:
        env = dict(os.environ,LD_LIBRARY_PATH=str(out/"bin"))
        ld = subprocess.check_output(["ldd",out/"bin/whole"],env=env,text=True)
        ref_path = Path(next(s.split("=>")[1].split()[0] for s in ld.splitlines() if "libzstd.so.1 =>" in s)).resolve()
        assert ref_path==(out/"bin"/lib).resolve()
        for case,r in cases.items():
            for role in ROLES:
                args = [out/"bin/go-probe"] if role=="go" else [out/"bin/whole",out/"bin/vort.so" if role=="vort" else "libzstd"]
                command = ["taskset","-c",str(cpu),*args,out/"inputs"/(case+".zst"),out/"inputs"/(case+".raw"),"1"]
                sample = json.loads(subprocess.check_output(command,env=env))
                assert len(sample)==1 and sample[0]["thread_ns"]>0 and sample[0]["wall_ns"]>0
                replays+=1
    for name in studies:
        path = OBJ / (name+".tar.xz")
        files = archive(path)
        dest = out / name
        store(dest,files)
        subprocess.run([sys.executable,"-B",dest/"verify.py"],cwd=dest,check=True)
    return {"visits":len(data),"decodes":result["measured_decodes"],"excluded_visits":len(initial),"wires":len(cases),"verified_images":len(paths),"replay_visits":replays,"descriptive_studies":list(studies),"wall_vort_over_libzstd":result["wall_ns"]["equal_weight_eight_rows"]["vort_over_libzstd"]["geomean"]}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--restore",type=Path,help="Keep the reconstructed records, images, inputs, statistics and diagnostic proofs in an empty directory")
    parser.add_argument("--replay",action="store_true",help="Replay all three original images against every frame on x86-64 Linux")
    parser.add_argument("--cpu",type=int,default=4)
    opt=parser.parse_args()
    if opt.restore:
        opt.restore.mkdir(parents=True,exist_ok=True)
        if any(opt.restore.iterdir()):parser.error("--restore requires an empty directory")
        print(encode(verify(opt.restore.resolve(),opt.replay,opt.cpu,("profiles","memory"))),end="")
    else:
        with tempfile.TemporaryDirectory(prefix="vort-whole-verify-") as td:
            print(encode(verify(Path(td),opt.replay,opt.cpu,("profiles","memory"))),end="")

if __name__=="__main__":
    main()
