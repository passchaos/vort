"""Seal the completed matrix without rewriting its incomplete first run."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import tarfile


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def pack(root, producer, checkout, supplement, patch, destination):
    original = json.loads((root / "summary.json").read_bytes())
    complete = json.loads((root / "summary-complete.json").read_bytes())
    assert (root / "run.exit").read_text().strip() == "2"
    assert original["rows"] == 143 and not original["complete"]
    assert (root / "completion.exit").read_text().strip() == "0"
    assert complete["rows"] == 144 and complete["complete"]
    assert len(json.loads((root / "progress.json").read_bytes())["initial"]) == 143
    files = {}

    def add(path, name):
        assert path.is_file() and not path.is_symlink(), path
        assert name not in files, name
        files[name] = path.read_bytes()

    # Preserve every matrix child, including rejected windows, and every
    # original/completion receipt. The matrix contains only these text types.
    for item in sorted(root.rglob("*")):
        if item.is_file():
            assert item.suffix in {".json", ".log", ".exit", ".py", ".txt"}, item
            add(item, str(item.relative_to(root)))
    stages = ("final-contracts", "final-build", "portable-i386",
              "portable-wasm-object", "portable-wasm-compile", "portable-wasm-run",
              "supplement")
    for stage in stages:
        for suffix in (".command.json", ".exit", ".log"):
            add(producer / (stage + suffix), "producer/" + stage + suffix)
    for name in ("candidate.json", "final-source.patch", "source.patch", "worktree.txt",
                 "portable-queue.py", "portable-queue.exit", "portable-queue.log",
                 "portable-queue-initial.exit", "portable-queue-initial.log",
                 "portable-source-sha256.txt", "portable.exit", "matrix-admission.json",
                 "pre-freeze-source.patch", "interrupted-build.json", "build.command.json",
                 "build.log", "contracts.command.json", "contracts.exit", "contracts.log"):
        add(producer / name, "producer/" + name)
    add(producer / "aggregate.json", "screen/aggregate.json")
    add(patch, "supplement/source.patch")
    for name in ("src/zstd.zig", "src/zstd/sequence/medium_noalias_tests.zig"):
        add(checkout / name, "sources/frozen/" + name)
        add(supplement / name, "sources/supplement/" + name)
    tools = Path(__file__).resolve().parents[5] / "tools/decode"
    for name in ("pmu_evidence.py", "fixtures.py", "evidence.py", "matrix.py"):
        add(tools / name, "tools/decode/" + name)
    add(tools.parent / "wasi_test_gate.js", "tools/wasi_test_gate.js")
    for name in ("pack.py", "replay.py"):
        add(Path(__file__).resolve().parent / name, "archive-tools/" + name)
    provenance = {"matrix_root": str(root), "producer_root": str(producer),
                  "production_checkout": str(checkout), "supplement_checkout": str(supplement),
                  "supplement_patch_origin": str(patch),
                  "production_source_patch_sha256": sha256(files["producer/final-source.patch"]),
                  "supplement_patch_sha256": sha256(files["supplement/source.patch"]),
                  "scope": "Full matrix plus focused validation; repository gate is separate",
                  "excluded": "Binaries, object files, caches, shared libraries, plaintext and wire files"}
    files["archive-provenance.json"] = (json.dumps(provenance, indent=2, sort_keys=True) + "\n").encode()
    inventory = {name: {"bytes": len(data), "sha256": sha256(data)} for name, data in sorted(files.items())}
    files["inventory.json"] = (json.dumps(inventory, indent=2, sort_keys=True) + "\n").encode()
    with tarfile.open(destination, "w:xz", preset=3) as archive:
        for name, data in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            info.mtime = info.uid = info.gid = 0
            archive.addfile(info, io.BytesIO(data))
    print(json.dumps({"files": len(files), "uncompressed_bytes": sum(map(len, files.values())),
                      "archive_bytes": destination.stat().st_size, "sha256": sha256(destination.read_bytes())}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("producer", type=Path)
    parser.add_argument("checkout", type=Path)
    parser.add_argument("supplement", type=Path)
    parser.add_argument("patch", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    pack(args.root, args.producer, args.checkout, args.supplement, args.patch, args.destination)
