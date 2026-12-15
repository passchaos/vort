"""Seal current-source Medium confirmation epochs."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import tarfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("capture", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
source = args.capture.resolve()
output = args.output.resolve()
assert source.is_dir() and output.is_dir() and not (output / "confirmation.tar.xz").exists()
roots = {"current-source", "current-source-initial", "verify-confirmation.py"}
paths = sorted(p for p in source.rglob("*") if p.is_file() and not p.is_symlink()
               and p.relative_to(source).parts[0] in roots
               and "__pycache__" not in p.relative_to(source).parts)
index = {}

with tarfile.open(output / "confirmation.tar.xz", "x:xz", preset=4) as archive:
    for path in paths:
        data = path.read_bytes()
        name = str(path.relative_to(source))
        index[name] = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        member = tarfile.TarInfo(name)
        member.size = len(data)
        archive.addfile(member, io.BytesIO(data))
    payload = (json.dumps(index, indent=2, sort_keys=True) + "\n").encode()
    member = tarfile.TarInfo("confirmation-index.json")
    member.size = len(payload)
    archive.addfile(member, io.BytesIO(payload))

data = (output / "confirmation.tar.xz").read_bytes()
metadata = {
    "schema": "vort.zstd-medium-packed-short-copy-confirmation.v1",
    "members": len(index) + 1,
    "indexed_files": len(index),
    "uncompressed_file_bytes": sum(item["bytes"] for item in index.values()),
    "archive_bytes": len(data),
    "archive_sha256": hashlib.sha256(data).hexdigest(),
}
(output / "confirmation-archive.json").write_text(json.dumps(metadata, indent=2) + "\n")
print(json.dumps(metadata))
