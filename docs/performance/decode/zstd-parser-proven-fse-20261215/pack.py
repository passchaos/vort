import hashlib
import io
import json
from pathlib import Path
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOTS = {
    "candidate": Path("/tmp/vort-zstd-parser-proven-fse-20261215.asn2txdd"),
    "reference": Path("/tmp/vort-zstd-reference-hotpaths-20261215.iqy574yv"),
}


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def main():
    root = ROOTS["candidate"]
    registry = json.loads((root / "registry.json").read_bytes())
    identities = json.loads((root / "source-identity.json").read_bytes())
    assert all(sha((Path(registry["source"]) / name).read_bytes()) == digest for name, digest in identities.items())
    aggregate = json.loads((root / "aggregate.json").read_bytes())
    assert (root / "pilot.exit").read_text().strip() == "0" and aggregate["complete"] and not aggregate["screen_can_advance"]
    assert all((root / (stage + ".exit")).read_text().strip() == "0" for stage in
               ("contracts", "probe-build", "reservoir-control", "real-control", "source-control", "inplace-control"))
    files, paths = {}, {}
    for prefix, directory in ROOTS.items():
        for path in sorted(directory.rglob("*")):
            if not path.is_file() or "debug-build" in path.parts or "__pycache__" in path.parts or path.suffix == ".data":
                continue
            blob = path.read_bytes()
            assert not blob.startswith(b"\x7fELF") and path.suffix not in (".o", ".so", ".pyc")
            name = prefix + "/" + path.relative_to(directory).as_posix()
            files[name], paths[name] = blob, path
    hashes = {name: sha(blob) for name, blob in files.items()}
    files["internal-SHA256SUMS.json"] = (json.dumps(hashes, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(PACKAGE / "raw.tar.xz", "w:xz", preset=6) as archive:
        for name, blob in files.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(blob), 0o644, 0
            archive.addfile(info, io.BytesIO(blob))
    assert all(sha(paths[name].read_bytes()) == digest for name, digest in hashes.items())
    result = {"schema": "vort.zstd-parser-proven-fse-preservation.v1", "archive_members": len(files),
              "indexed_members": len(hashes), "uncompressed_bytes": sum(map(len, files.values())),
              "raw_sha256": sha((PACKAGE / "raw.tar.xz").read_bytes()), "original_inputs_unchanged": True,
              "original_perf_data_in_nested_parent_profile": True, "input_sha256": hashes}
    (PACKAGE / "preservation.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({key: value for key, value in result.items() if key != "input_sha256"}, indent=2))


if __name__ == "__main__":
    main()
