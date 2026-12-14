"""Seal the terminal grouped all-FSE matrix and its exact source receipts."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


def pack(root, destination, parent_hold):
    producer = Path((root / "candidate-dir.txt").read_text().strip())
    candidate = json.loads((root / "candidate.json").read_bytes())
    base = json.loads((root / "frozen.json").read_bytes())
    summary = json.loads((root / "summary.json").read_bytes())
    assert (root / "run.exit").read_text().strip() == "0"
    assert summary["complete"] and summary["rows"] == 144
    assert len(json.loads((root / "progress.json").read_bytes())["initial"]) == 144
    checkout = Path((producer / "worktree.txt").read_text().strip())

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=checkout)

    assert not git("status", "--porcelain"), "Frozen candidate checkout is dirty"
    assert git("rev-parse", "HEAD").decode().strip() == candidate["revision"]
    assert git("rev-parse", "HEAD^").decode().strip() == base["source"]["revision"]
    patch = (producer / "source.patch").read_bytes()
    assert git("diff", "--binary", "HEAD^", "HEAD") == patch
    assert digest(patch) == candidate["patch_sha256"]
    for path, expected in ((base["probe"], base["probe_sha256"]),
                           (candidate["executable"], candidate["sha256"])):
        assert digest(Path(path).read_bytes()) == expected
    files = {}

    def add(path, name):
        assert path.is_file() and not path.is_symlink(), path
        assert name not in files, name
        files[name] = path.read_bytes()

    # Archive the entire text-only matrix, including every discarded SMT
    # window and the original producer pack/verify scripts.
    for item in sorted(root.rglob("*")):
        if item.is_file():
            assert item.suffix in {".json", ".log", ".exit", ".py", ".txt"}, item
            add(item, str(item.relative_to(root)))
    for stage in ("test", "baseline", "candidate", "x86", "wasm"):
        assert (producer / (stage + ".exit")).read_text().strip() == "0"
        for suffix in (".exit", ".log"):
            add(producer / (stage + suffix), "validation/" + stage + suffix)
    for name in ("source.patch", "experiment-revision.txt", "candidate-provenance.json",
                 "worktree.txt", "baseline-worktree.txt", "frozen.json", "queue.py"):
        add(producer / name, "producer/" + name)

    names = ("src/zstd.zig", "src/zstd/sequence/generic_split.zig",
             "src/zstd/sequence/generic_split_tests.zig")
    source_hashes = {}
    for name in names:
        data = git("show", candidate["revision"] + ":" + name)
        assert data == (checkout / name).read_bytes()
        files["sources/" + name] = data
        source_hashes[name] = digest(data)
    tools = Path(__file__).resolve().parents[5] / "tools/decode"
    for name in ("pmu_evidence.py", "fixtures.py", "evidence.py", "matrix.py"):
        add(tools / name, "tools/decode/" + name)
        assert files["tools/decode/" + name] == git("show", candidate["revision"] + ":tools/decode/" + name)
    for name in ("pack.py", "replay.py"):
        add(Path(__file__).resolve().parent / name, "archive-tools/" + name)
    add(parent_hold, "parent-supervision/performance-hold.json")
    provenance = {
        "matrix_root": str(root), "producer_root": str(producer),
        "candidate_checkout": str(checkout), "candidate_revision": candidate["revision"],
        "candidate_parent_revision": base["source"]["revision"],
        "candidate_source_sha256": source_hashes,
        "patch_sha256": digest(patch), "frozen_manifest_sha256": digest(files["frozen.json"]),
        "parent_hold_origin": str(parent_hold),
        "scope": "144-row grouped all-FSE native matrix and focused validation receipts",
        "excluded": "Binaries, objects, caches, shared libraries, plaintext, wire bytes and earlier screen children",
    }
    files["archive-provenance.json"] = (json.dumps(provenance, indent=2, sort_keys=True) + "\n").encode()
    inventory = {name: {"bytes": len(data), "sha256": digest(data)} for name, data in sorted(files.items())}
    files["inventory.json"] = (json.dumps(inventory, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(destination, "w:xz", preset=3) as archive:
        for name, data in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            info.mtime = info.uid = info.gid = 0
            archive.addfile(info, io.BytesIO(data))
    print(json.dumps({"files": len(files), "uncompressed_bytes": sum(map(len, files.values())),
                      "archive_bytes": destination.stat().st_size, "sha256": digest(destination.read_bytes())}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--parent-hold", type=Path, required=True,
                        help="Separate parent supervisor receipt; not a child isolation record")
    args = parser.parse_args()
    pack(args.root, args.destination, args.parent_hold)
