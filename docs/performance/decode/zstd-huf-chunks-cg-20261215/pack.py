#!/usr/bin/env python3
"""Bind the already captured static evidence; never build or execute probes."""

import hashlib
import io
import json
import pathlib
import tarfile


def main():
    root = pathlib.Path(__file__).resolve().parent
    files = []
    for directory in ("original", "end", "data"):
        files.extend(path for path in (root / directory).rglob("*") if path.is_file())
    files.extend(root / name for name in ("pack.py", "replay.py", "preservation.json"))
    files.sort(key=lambda path: str(path.relative_to(root)))
    for name in ("pack.py", "replay.py"):
        blob = (root / name).read_bytes()
        if not blob.endswith(b"\n") or blob.endswith(b"\n\n"):
            raise ValueError(name + ": require exactly one EOF newline")
        if any(line.endswith((b" ", b"\t")) for line in blob.splitlines()):
            raise ValueError(name + ": trailing whitespace")
        compile(blob, name, "exec")
    inventory = {}
    with tarfile.open(root / "raw.tar.xz", "w:xz", preset=6) as archive:
        for path in files:
            name = str(path.relative_to(root))
            blob = path.read_bytes()
            if blob.startswith(b"\x7fELF") or any(part in (".zig-cache", "__pycache__", "corpus") for part in path.parts):
                raise ValueError("excluded artifact: " + name)
            if path.suffix in (".wasm", ".bin", ".wire", ".plain"):
                raise ValueError("excluded payload: " + name)
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.mtime = len(blob), 0o644, 0
            archive.addfile(member, io.BytesIO(blob))
            inventory[name] = {"bytes":len(blob), "sha256":hashlib.sha256(blob).hexdigest()}
    raw = (root / "raw.tar.xz").read_bytes()
    result = {"schema":"vort-zstd-huf-chunks-static-index-v1", "raw_sha256":hashlib.sha256(raw).hexdigest(), "raw_bytes":len(raw), "members":len(inventory), "files":inventory}
    (root / "archive-index.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({key:result[key] for key in ("raw_sha256", "raw_bytes", "members")}, indent=2))


if __name__ == "__main__":
    main()
