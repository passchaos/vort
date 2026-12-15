import hashlib
import io
import json
from pathlib import Path
import tarfile

PACKAGE = Path(__file__).resolve().parent
ROOT = Path("/tmp/vort-zstd-default-asm-baseline-20261215.qyrmocty")


def sha(blob):
    return hashlib.sha256(blob).hexdigest()


def main():
    manifest = json.loads((ROOT / "manifest.json").read_bytes())
    result = json.loads((ROOT / "result.json").read_bytes())
    assert result["complete"] and result["qualified_rows"] == 144
    assert (ROOT / "run.exit").read_text().strip() == "2"
    assert (ROOT / "completion.exit").read_text().strip() == "0"
    assert (ROOT / "asm-runtime-sao.exit").read_text().strip() == "0"
    source = Path("/home/passchaos/project-z/vort")
    identity = json.loads((ROOT / "source-identity.json").read_bytes())
    assert all(sha((source / name).read_bytes()) == digest for name, digest in identity.items())
    protected = json.loads((ROOT / "protected-inputs.json").read_bytes())
    assert all(sha(Path(name).read_bytes()) == digest for name, digest in protected.items())
    assert sha(Path(manifest["probe"]).read_bytes()) == manifest["probe_sha256"]
    files, paths = {}, {}
    for path in sorted(ROOT.rglob("*")):
        if not path.is_file() or "__pycache__" in path.parts:
            continue
        blob = path.read_bytes()
        assert not blob.startswith(b"\x7fELF") and path.suffix not in (".o", ".so", ".pyc")
        name = "producer/" + path.relative_to(ROOT).as_posix()
        files[name], paths[name] = blob, path
    hashes = {name: sha(blob) for name, blob in files.items()}
    files["internal-SHA256SUMS.json"] = (json.dumps(hashes, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(PACKAGE / "raw.tar.xz", "w:xz", preset=6) as archive:
        for name, blob in files.items():
            member = tarfile.TarInfo(name)
            member.size, member.mode, member.mtime = len(blob), 0o644, 0
            archive.addfile(member, io.BytesIO(blob))
    assert all(sha(paths[name].read_bytes()) == digest for name, digest in hashes.items())
    preservation = {"schema": "vort.zstd-default-asm-baseline-preservation.v1", "members": len(files),
                    "indexed_members": len(hashes), "uncompressed_bytes": sum(map(len, files.values())),
                    "raw_sha256": sha((PACKAGE / "raw.tar.xz").read_bytes()), "original_inputs_unchanged": True,
                    "source_files_verified": len(identity), "protected_inputs_verified": len(protected),
                    "input_sha256": hashes}
    (PACKAGE / "preservation.json").write_text(json.dumps(preservation, indent=2) + "\n")
    print(json.dumps({key: value for key, value in preservation.items() if key != "input_sha256"}, indent=2))


if __name__ == "__main__":
    main()
