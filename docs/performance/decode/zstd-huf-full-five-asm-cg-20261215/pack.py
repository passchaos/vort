import hashlib
import io
import json
from pathlib import Path
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOTS = {
    "records": Path("/tmp/vort-zstd-full-five-asm-20261215"),
    "authoring": Path("/tmp/vort-zstd-full-five-asm-contracts-20261215"),
}


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def main():
    root = ROOTS["records"]
    registry = json.loads((root / "registry.json").read_bytes())
    source = Path(registry["source"])
    identity = json.loads((root / "source-identity.json").read_bytes())
    assert len(identity) == 3316
    assert all(sha((source / name).read_bytes()) == digest for name, digest in identity.items())
    final = json.loads((root / "final-verification.json").read_bytes())
    assert len(final["stages"]) == 6 and all(v["exit"] == 0 for v in final["stages"].values())
    assert final["decision"] == "REJECT_NO_TIMING" and final["timing_executions"] == 0
    files, paths = {}, {}
    for prefix, directory in ROOTS.items():
        for path in sorted(directory.rglob("*")):
            if not path.is_file() or "__pycache__" in path.parts:
                continue
            blob = path.read_bytes()
            assert not blob.startswith(b"\x7fELF") and path.suffix not in (".o", ".so", ".pyc")
            name = prefix + "/" + path.relative_to(directory).as_posix()
            files[name], paths[name] = blob, path
    hashes = {name: sha(blob) for name, blob in files.items()}
    files["internal-SHA256SUMS.json"] = (json.dumps(hashes, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(PACKAGE / "raw.tar.xz", "w:xz", preset=6) as archive:
        for name, blob in files.items():
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.mtime = len(blob), 0o644, 0
            archive.addfile(member, io.BytesIO(blob))
    assert all(sha(paths[name].read_bytes()) == digest for name, digest in hashes.items())
    preservation = {
        "schema": "vort.zstd-full-five-asm-preservation.v1",
        "raw_sha256": sha((PACKAGE / "raw.tar.xz").read_bytes()),
        "raw_bytes": (PACKAGE / "raw.tar.xz").stat().st_size,
        "members": len(files), "indexed_members": len(hashes),
        "uncompressed_bytes": sum(map(len, files.values())),
        "source_files_verified": len(identity), "original_inputs_unchanged": True,
        "input_sha256": hashes,
    }
    (PACKAGE / "preservation.json").write_text(json.dumps(preservation, indent=2) + "\n")
    print(json.dumps({k: v for k, v in preservation.items() if k != "input_sha256"}, indent=2))


if __name__ == "__main__":
    main()
