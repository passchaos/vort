#!/usr/bin/env python3
"""Package wide9 evidence only after the parent has authorized the final run."""
import argparse
import io
import json
from pathlib import Path
import shutil
import tarfile
import tempfile

import verify


def write(path, data):
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_bytes(data)
    temporary.replace(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("/tmp/vort-br-wide-independent-20261210.97phvfzu"))
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[4])
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--validate-only", action="store_true", help="Replay/live-check without generating a final package")
    parser.add_argument("--negative-tests", action="store_true", help="Reject controlled mutations in the temporary staging copy")
    args = parser.parse_args()
    root, repo, output = args.root.resolve(), args.repo.resolve(), args.output.resolve()
    completion = root / "full-matrix-isolated/summary.json"
    verify.require(completion.is_file(), "Full matrix is not complete; no package may be generated yet")
    full = json.loads(completion.read_text())
    verify.require(full.get("schema") == "vort.wide9-paired-summary.v2" and full.get("complete") is True and
                   len(full["rows"]) == 78, "Refusing incomplete or unisolated full-matrix evidence")
    checks = json.loads((root / "full-matrix-isolated/isolation-checks.json").read_text())
    verify.require(len(checks) == 157 and checks[-1]["stage"] == "completion", "Isolation checkpoints incomplete")
    verify.require((root / "timing-quarantine.json").is_file(), "The invalid epochs must be retained with quarantine metadata")
    files = {}
    allowed = {".json", ".py", ".patch", ".asm", ".log", ".txt", ".zig"}
    for path in sorted(root.iterdir()):
        if path.is_file() and path.suffix in allowed and not path.name.startswith("archive-"):
            files[path.name] = path.read_bytes()
    for name in ("candidate-screen", "candidate-screen-pinned", "pmu", "full-matrix", "control-confirmation", "full-matrix-isolated"):
        for path in sorted((root / name).rglob("*")):
            if path.is_file():
                verify.require(path.suffix in {".json", ".txt"} and not path.is_symlink(), "Unexpected raw evidence member")
                files[str(path.relative_to(root))] = path.read_bytes()
    prototype, integrated = verify.read_json(root, "source.json"), verify.read_json(root, "integrated-source.json")
    for label, source, tree in (("prototype", prototype, root / "tree"), ("integrated", integrated, repo)):
        for name, digest in source["files"].items():
            content = (tree / name).read_bytes()
            verify.require(verify.sha(content) == digest, "Frozen source changed: " + label + "/" + name)
            files["sources/" + label + "/" + name] = content
    base = verify.read_json(root, "baseline-manifest.json")
    for name in verify.HELPERS:
        content = (repo / name).read_bytes()
        verify.require(verify.sha(content) == base["source"]["sha256"][name], "Decode validator no longer matches frozen source")
        files[name] = content
    baseline_tool = repo / "docs/performance/decode/current-baseline-20261210/verify.py"
    files["support/baseline_verify.py"] = baseline_tool.read_bytes()
    paths = {"prototype": str(root / "candidate-probe"), "integrated": str(root / "integrated-probe")}
    files["support/executables.json"] = json.dumps(paths, indent=2).encode() + b"\n"
    for name in ("br-wide9-wasm.json", "br-wide-tiers-wasm.json"):
        files["validation/" + name] = (repo / "zig-out" / name).read_bytes()
    verify.require(all(not data.startswith((b"\x7fELF", b"\0asm")) for data in files.values()), "Binary in evidence collection")
    print("Validating complete raw evidence and recomputing paired statistics before publication...", flush=True)
    with tempfile.TemporaryDirectory(prefix="vort-wide9-package-") as directory:
        extracted = Path(directory)
        for name, content in files.items():
            target = extracted / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)
        result = verify.validate(extracted, live=True, repo=repo)
        if args.negative_tests:
            print("Negative mutations rejected: " + ", ".join(verify.negative_tests(extracted)), flush=True)
    if args.validate_only:
        print(f"PREFLIGHT PASS: {len(files)} members; v2 gates {result['full_matrix']['gates']}; "
              "old full/confirmation remain timing-ineligible; no final package generated", flush=True)
        return
    output.mkdir(parents=True, exist_ok=True)
    archive_path = output / "evidence.tar.xz"
    temporary = archive_path.with_suffix(".xz.tmp")
    with tarfile.open(temporary, "w:xz", preset=6, format=tarfile.PAX_FORMAT) as archive:
        for name, content in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size, info.mode, info.mtime = len(content), 0o644, 0
            archive.addfile(info, io.BytesIO(content))
    temporary.replace(archive_path)
    write(output / "summary.json", (json.dumps(result, indent=2, allow_nan=False) + "\n").encode())
    for name in ("pack.py", "verify.py"):
        original = Path(__file__).resolve().parent / name
        if original != output / name:
            shutil.copyfile(original, output / name)
    source_members = {name: verify.sha(data) for name, data in files.items()
                      if name in verify.HELPERS or name in verify.PROTOCOL_HASHES or name in {"screen.py", "pmu.py"}
                      or name.startswith("sources/")}
    manifest = {"schema": "vort.wide9-evidence-package.v2", "archive_members": len(files),
                "counts": result["counts"], "source_members": source_members,
                "timing_eligibility": result["timing_eligibility"],
                "binary_policy": "No ELF, WASM, raw sections or input/wire fixtures archived; hashes and text identities retained",
                "files": {name: verify.identity(output / name) for name in ("evidence.tar.xz", "summary.json", "pack.py", "verify.py")}}
    write(output / "manifest.json", (json.dumps(manifest, indent=2) + "\n").encode())
    print(f"Packed {len(files)} text/source members; isolated-only gate results {result['full_matrix']['gates']}; "
          "old full+confirmation timing-ineligible; no commit performed", flush=True)


if __name__ == "__main__":
    main()
