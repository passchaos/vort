"""Verify raw evidence for the sole-block and four-stream sizing experiments."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

pkg = Path(__file__).resolve().parent
archives = ("preflight", "sole-contracts", "sole-cross", "count-contracts", "count-timing",
            "before-call-site-guard", "call-site-screen", "current-source", "current-contracts", "current-cross")
with tempfile.TemporaryDirectory() as tmp:
    for label in archives:
        dest = Path(tmp) / label
        dest.mkdir()
        with tarfile.open(pkg / (label + ".tar.xz")) as archive:
            for entry in archive:
                path = (dest / entry.name).resolve()
                if not entry.isfile() or not path.is_relative_to(dest):
                    raise ValueError(entry.name)
                path.parent.mkdir(exist_ok=True, parents=True)
                with path.open("xb") as file:
                    file.write(archive.extractfile(entry).read())
        for line in (dest / "SHA256SUMS").read_text().splitlines():
            digest, name = line.split("  ", 1)
            path = (dest / name).resolve()
            if not path.is_relative_to(dest) or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
                raise ValueError(name)
        if label in ("sole-contracts", "count-contracts", "count-timing", "before-call-site-guard",
                     "current-source", "current-contracts", "current-cross"):
            subprocess.run([sys.executable, "-B", "verify.py"], cwd=dest, check=True)
        if label == "sole-cross":
            report = json.loads((dest / "summary.json").read_text())
            for target in ("aarch64-linux-musl", "x86-linux-musl", "wasm32-wasi"):
                result = json.loads((dest / (target + ".json")).read_text())
                assert result["summary"] == "All 16 tests passed."
                assert result["binary_sha256"] == report["results"][target]["binary_sha256"]
                assert all(command["exit_code"] == 0 for command in result["commands"])
                print(target, result["summary"], result["binary_sha256"])
