import hashlib
import io
import json
from pathlib import Path
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOT = Path("/tmp/vort-zstd-stream-pack-reset-20261215")


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def main():
    registry = json.loads((ROOT / "registry.json").read_bytes())
    source = Path(registry["source"])
    identity = json.loads((ROOT / "source-identity.json").read_bytes())
    assert len(identity) == 3316
    assert all(sha((source / name).read_bytes()) == digest for name, digest in identity.items())
    decision = json.loads((ROOT / "decision.json").read_bytes())
    assert decision["decision"] == "REJECT_PERFORMANCE" and decision["qualified_rows"] == 7
    assert decision["windows"] == 14 and decision["child_reports"] == 672
    assert (ROOT / "pilot-runner.exit").read_text().strip() == "0"
    assert (ROOT / "perf-preparation/pilot.exit").read_text().strip() == "0"
    assert all(v["exit"] == 0 for v in json.loads((ROOT / "final-verification.json").read_bytes())["stages"].values())
    files, paths = {}, {}
    for path in sorted(ROOT.rglob("*")):
        if not path.is_file() or "__pycache__" in path.parts:
            continue
        blob = path.read_bytes()
        assert not blob.startswith(b"\x7fELF") and path.suffix not in (".o", ".so", ".pyc")
        name = "records/" + path.relative_to(ROOT).as_posix()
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
        "schema": "vort.zstd-stream-pack-reset-preservation.v1",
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
