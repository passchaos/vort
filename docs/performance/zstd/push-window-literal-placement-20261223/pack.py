"""Package the four development observations and reversible native image differences."""
from pathlib import Path
import gzip
import hashlib
import io
import json
import os
import subprocess
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
DATA = HERE.parent
REPO = HERE.parents[3]
BASE = DATA/"zstd-block-local-checksum-clock-20261223/private/candidate.so"
ROLES = ["local-window-kernel","contiguous-history-kernel","window-literal-tail","window-tail-release-screen"]
sha = lambda b: hashlib.sha256(b).hexdigest()
records, images = {}, {}
identities = {"base":sha(BASE.read_bytes())}
tree = "e6a71c9a983df95758c3f84058f6b8e3c2f30e93"
parent = "ffd540df9ea0f544bdf5f69611065480f6a9a307"
records["parent.patch"] = subprocess.check_output(["git","-C",REPO,"diff","--binary",parent+":src",tree])


def archive(name, files):
    with tarfile.open(HERE/name,"w:xz",preset=5) as out:
        for n,v in sorted(files.items()):
            entry = tarfile.TarInfo(n)
            entry.size = len(v)
            entry.mode = 0o644
            out.addfile(entry,io.BytesIO(v))


for role in ROLES:
    d = DATA/("zstd-push-"+role+"-20261223")
    build = json.loads((d/"build.json").read_bytes())
    assert build["src_tree"] == tree
    for p in sorted(d.iterdir()):
        if p.suffix in {".json",".jsonl",".py",".gz",".zig",".asm",".patch"} and p.name!="cache-cleanup.json":
            records[role+"/"+p.name]=p.read_bytes()
    binary = Path((d/"work").read_text().strip())/"candidate.so"
    assert sha(binary.read_bytes())==build["image"]
    identities[role]=build["image"]
    images[role+".zst"] = subprocess.check_output(["zstd","-q","-10","-T1","--long=26",
        "--patch-from="+str(BASE),"-c",binary])
resources = DATA/"zstd-push-local-window-contract-20261223/resources"
for name in ["identity.json","whole.json","whole-general.json","whole.py"]:
    records["early-stack/"+name]=(resources/name).read_bytes()
clockless = DATA/"zstd-step-sequence-capacity-20261223/observer.tar.xz"
with tarfile.open(clockless,"r:xz") as ar:
    images["clockless.so"]=ar.extractfile("runner.so").read()
pmu = DATA/"zstd-push-sequence-fallthrough-20261223"
images["pmu.so"]=gzip.decompress((pmu/"runner.so.gz").read_bytes())
records["drivers/pmu.c"]=(pmu/"runner.c").read_bytes()
identities.update({k:sha(images[k]) for k in ["clockless.so","pmu.so"]})
archive("records.tar.xz",records)
archive("images.tar.xz",images)
(HERE/"index.json").write_text(json.dumps(dict(roles=ROLES,images=identities,parent=parent,tree=tree,
    clock_manifest=sha((REPO/"docs/performance/zstd/block-local-checksum-clock-20261223/SHA256SUMS").read_bytes()),
    entries={n:sha(b) for n,b in sorted(records.items())},
    payloads={n:sha(b) for n,b in sorted(images.items())}),indent=2)+"\n")
