"""Recompute all registered timing decisions from the frozen, ordinary child reports."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parent
receipt = json.loads((root / "finish-receipt.json").read_bytes())
archive = root / "observations.tar.xz"
assert hashlib.sha256(archive.read_bytes()).hexdigest() == receipt["archive_sha256"]
with TemporaryDirectory() as tmp:
    work = Path(tmp)
    with tarfile.open(archive, "r|xz") as source:
        for member in source:
            assert member.isfile()
            if not member.name.startswith("records/"):
                continue
            path = work / member.name.removeprefix("records/")
            assert path.resolve().is_relative_to(work) and not path.exists()
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as out:
                shutil.copyfileobj(source.extractfile(member), out)
    subprocess.run([sys.executable, "-B", "analyze.py"], cwd=work, check=True)
    result = json.loads((work / "summary.json").read_bytes())
    assert result["decision"] == receipt["decision"] == "rejected"
    assert hashlib.sha256((work / "summary.json").read_bytes()).hexdigest() == receipt["summary_sha256"]
    assert (result["slots"], result["planned"], result["total_children"]) == (88, 88, 1094)
    assert result["below_control_floor"] == {}
    assert (root / "per-row.csv").read_bytes() == (work / "per-row.csv").read_bytes()
    print("Verified all 88 paired slots and 1,094 child reports")
