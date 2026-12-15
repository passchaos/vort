import hashlib
import io
import json
from pathlib import Path
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOTS = {
    "records": Path("/tmp/vort-zstd-huf-phases-20261215.lv6zufpk"),
    "authoring": Path("/tmp/vort-zstd-huf-phases-contracts-20261215"),
}


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def main():
    root = ROOTS["records"]
    registry = json.loads((root / "registry.json").read_bytes())
    identities = json.loads((root / "source-identity.json").read_bytes())
    assert all(sha((Path(registry["source"]) / name).read_bytes()) == digest for name, digest in identities.items())
    final = json.loads((root / "final-verification.json").read_bytes())
    assert all(stage["exit"] == 0 for stage in final["stages"].values())
    assert json.loads((root / "cg-screen.json").read_bytes())["decision"] == "REJECT_NO_TIMING"
    files, paths = {}, {}
    for prefix, directory in ROOTS.items():
        for path in sorted(directory.rglob("*")):
            if not path.is_file():
                continue
            name = prefix + "/" + path.relative_to(directory).as_posix()
            blob = path.read_bytes()
            assert not blob.startswith(b"\x7fELF") and "__pycache__" not in path.parts
            files[name], paths[name] = blob, path
    hashes = {name: sha(blob) for name, blob in files.items()}
    files["internal-SHA256SUMS.json"] = (json.dumps(hashes, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(PACKAGE / "raw.tar.xz", "w:xz", preset=6) as archive:
        for name, blob in files.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(blob), 0o644, 0
            archive.addfile(info, io.BytesIO(blob))
    assert all(sha(paths[name].read_bytes()) == digest for name, digest in hashes.items())
    preservation = {"schema": "vort.zstd-huf-phases-preservation.v1", "archive_members": len(files),
                    "indexed_members": len(hashes), "uncompressed_bytes": sum(map(len, files.values())),
                    "raw_sha256": sha((PACKAGE / "raw.tar.xz").read_bytes()),
                    "original_inputs_unchanged": True, "input_sha256": hashes}
    (PACKAGE / "preservation.json").write_text(json.dumps(preservation, indent=2) + "\n")
    print(json.dumps({key: value for key, value in preservation.items() if key != "input_sha256"}, indent=2))


if __name__ == "__main__":
    main()
